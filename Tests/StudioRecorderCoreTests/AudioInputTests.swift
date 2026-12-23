import Testing
@testable import StudioRecorderCore

@Suite struct AudioInputTests {
    let headset = AudioInput(id: "h", name: "Headset", connection: .bluetooth)
    let dock = AudioInput(id: "d", name: "Dock", connection: .wired)
    let camera = AudioInput(id: "c", name: "Camera", connection: .camera)

    @Test func anotherInputReplacesABluetoothHeadset() {
        #expect(automaticInput(system: headset, inputs: [headset, dock, camera]) == camera)
        #expect(automaticInput(system: headset, inputs: [headset]) == headset)
    }

    @Test func theSystemInputStaysWhenItIsNotBluetooth() {
        #expect(automaticInput(system: dock, inputs: [headset, dock, camera]) == dock)
        #expect(automaticInput(system: nil, inputs: []) == nil)
    }
}
