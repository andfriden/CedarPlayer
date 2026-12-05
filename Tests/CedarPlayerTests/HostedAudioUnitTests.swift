import XCTest
import AudioToolbox
@testable import CedarPlayer

final class HostedAudioUnitTests: XCTestCase {
    func testInfoRoundTripsThroughJSON() throws {
        let info = HostedAudioUnitInfo(componentType: kAudioUnitType_Effect,
                                       componentSubType: 0x64656c79,
                                       componentManufacturer: 0x6170706c,
                                       name: "AUDelay",
                                       manufacturer: "Apple")
        let data = try JSONEncoder().encode(info)
        let decoded = try JSONDecoder().decode(HostedAudioUnitInfo.self, from: data)

        XCTAssertEqual(decoded, info)
        XCTAssertTrue(decoded.isEffect)
        XCTAssertEqual(decoded.componentDescription.componentType, kAudioUnitType_Effect)
        XCTAssertEqual(decoded.componentDescription.componentSubType, 0x64656c79)
        XCTAssertEqual(decoded.componentDescription.componentManufacturer, 0x6170706c)
    }

    func testNonEffectComponentIsNotHosted() {
        let generator = HostedAudioUnitInfo(componentType: kAudioUnitType_Generator,
                                            componentSubType: 0,
                                            componentManufacturer: 0,
                                            name: "Tone",
                                            manufacturer: "Test")
        XCTAssertFalse(generator.isEffect)
    }

    func testStateRoundTripKeepsSelectionAndPluginState() throws {
        let info = HostedAudioUnitInfo(componentType: kAudioUnitType_MusicEffect,
                                       componentSubType: 0x74657374,
                                       componentManufacturer: 0x74657374,
                                       name: "Test Effect",
                                       manufacturer: "Test Lab")
        let state = HostedAudioUnitState(info: info, enabled: false, fullState: Data([1, 2, 3, 4]))
        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(HostedAudioUnitState.self, from: data)

        XCTAssertEqual(decoded.info, info)
        XCTAssertFalse(decoded.enabled)
        XCTAssertEqual(decoded.fullState, Data([1, 2, 3, 4]))
    }
}

@MainActor
final class HostedAudioUnitEngineTests: XCTestCase {
    func testLoadsAndRemovesBuiltInEffect() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: "hostedAudioUnitState")
        defaults.removeObject(forKey: "hostedAudioUnitState")
        defer {
            if let previous {
                defaults.set(previous, forKey: "hostedAudioUnitState")
            } else {
                defaults.removeObject(forKey: "hostedAudioUnitState")
            }
        }

        let engine = PlayerEngine()
        let info = HostedAudioUnitInfo(componentType: kAudioUnitType_Effect,
                                       componentSubType: 0x62706173,
                                       componentManufacturer: 0x6170706c,
                                       name: "AUBandpass",
                                       manufacturer: "Apple")
        engine.loadHostedAudioUnit(info)

        let deadline = Date().addingTimeInterval(5)
        while engine.hostedAULoading, Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        if let error = engine.hostedAUError {
            throw XCTSkip("Audio Unit unavailable in this environment: \(error)")
        }
        XCTAssertEqual(engine.hostedAUInfo?.name, "AUBandpass")
        XCTAssertFalse(engine.hostedAUParameters.isEmpty)

        engine.removeHostedAudioUnit()
        XCTAssertNil(engine.hostedAUInfo)
        XCTAssertTrue(engine.hostedAUParameters.isEmpty)
        XCTAssertNil(defaults.data(forKey: "hostedAudioUnitState"))
    }
}
