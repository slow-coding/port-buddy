//  What the whole machine is drawing, and what the battery is taking.
//
//  Two sources, both readable without root:
//
//  - `PowerTelemetryData` on the AppleSmartBattery node carries the numbers
//    the power management controller keeps: system load (what the machine is
//    using right now), adapter input, and battery power (positive while
//    charging, negative while running off the battery). It is in milliwatts.
//  - `IOPowerSources` says the battery percentage, whether it is charging and
//    how long until it is full — the same dictionary the battery menu reads.
//
//  Desktops have no AppleSmartBattery node and no IOPowerSources entry, so
//  both are optional and the footer simply says less on those machines.

import Foundation
import IOKit
import IOKit.ps

struct MachinePower {
    /// What the machine as a whole is using, in watts.
    var systemWatts: Double?
    /// Battery charge, 0–100.
    var batteryPercent: Int?
    /// Battery power in watts: positive while charging, negative while
    /// running off the battery. nil when there is no battery.
    var batteryWatts: Double?
    var isCharging = false
    /// An adapter is connected (a full battery still counts).
    var onExternalPower = false
    /// The adapter's rated wattage, when the PS layer knows it.
    var adapterWatts: Int?
}

enum PowerSource {
    static func read() -> MachinePower {
        var power = MachinePower()
        let telemetry = batteryTelemetry()
        if let telemetry {
            // Milliwatts → watts. Signed: the counter is a two's complement
            // value printed as unsigned by the IORegistry.
            power.systemWatts = value(telemetry["SystemLoad"]).map { $0 / 1000 }
            power.batteryWatts = value(telemetry["BatteryPower"]).map { $0 / 1000 }
        }
        applyPowerSources(&power)
        if let battery = power.batteryWatts {
            // The PS layer knows the state; the telemetry only knows a number.
            power.isCharging = power.isCharging || battery > 0.05
        }
        return power
    }

    // MARK: - IOKit

    /// `PowerTelemetryData` from the battery node, in milliwatts.
    private static func batteryTelemetry() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                 IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let property = IORegistryEntryCreateCFProperty(service,
                                                             "PowerTelemetryData" as CFString,
                                                             kCFAllocatorDefault, 0) else { return nil }
        return property.takeRetainedValue() as? [String: Any]
    }

    /// The values are unsigned in the dictionary even when they are negative
    /// (a discharging battery is a huge number), so they are read back as the
    /// signed integers they were stored as.
    private static func value(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber else { return nil }
        let unsigned = number.uint64Value
        return Double(Int64(bitPattern: unsigned))
    }

    // MARK: - IOPowerSources

    private static func applyPowerSources(_ power: inout MachinePower) {
        if let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let watts = adapter[kIOPSPowerAdapterWattsKey as String] as? Int {
            power.adapterWatts = watts
        }
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?
                .takeUnretainedValue() as? [String: Any] else { continue }
            let state = description[kIOPSPowerSourceStateKey as String] as? String
            power.onExternalPower = state == kIOPSACPowerValue
            if let current = description[kIOPSCurrentCapacityKey as String] as? Int,
               let max = description[kIOPSMaxCapacityKey as String] as? Int, max > 0 {
                power.batteryPercent = Int((Double(current) / Double(max) * 100).rounded())
            }
            if let charging = description[kIOPSIsChargingKey as String] as? Bool {
                power.isCharging = charging
            }
        }
    }
}
