import ChiakiLib
import GameController

/// Tay cầm (DualSense, Xbox, ... qua GameController) → ChiakiControllerState.
/// Theo tay cầm "current" (cái vừa bấm gần nhất). Tạo và dùng trên main thread.
// shortcut: chưa gửi gyro/accel và rung/haptics; GTA không cần, thêm khi có game dùng.
final class GamepadInput: @unchecked Sendable {
    static let touchpadMaxX: Float = 1919 // PS5, như chiaki-ng gui/src/streamsession.cpp
    static let touchpadMaxY: Float = 1079

    private let send: (ChiakiControllerState) -> Void
    private var state = ChiakiControllerState()
    private var touchIDs: [Int8?] = [nil, nil]
    private var observer: NSObjectProtocol?
    private weak var pad: GCExtendedGamepad?

    init(send: @escaping (ChiakiControllerState) -> Void) {
        self.send = send
        chiaki_controller_state_set_idle(&state)
        observer = NotificationCenter.default.addObserver(forName: .GCControllerDidBecomeCurrent, object: nil,
                                                          queue: .main) { [weak self] _ in self?.attach() }
        attach()
    }

    /// Gỡ handler khỏi tay cầm; gọi trên main trước khi bỏ đối tượng.
    func detach() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        pad?.valueChangedHandler = nil
        pad = nil
    }

    private func attach() {
        guard let pad = GCController.current?.extendedGamepad, pad !== self.pad else { return }
        self.pad?.valueChangedHandler = nil
        self.pad = pad
        // Nút PS và Create mặc định bị macOS chiếm (Launchpad, chụp màn hình): giữ lại cho PS5.
        pad.buttonHome?.preferredSystemGestureState = .disabled
        pad.buttonOptions?.preferredSystemGestureState = .disabled
        pad.valueChangedHandler = { [weak self] pad, _ in self?.update(pad) }
        update(pad)
    }

    private func update(_ pad: GCExtendedGamepad) {
        Self.apply(pad, to: &state)
        if let ds = pad as? GCDualSenseGamepad {
            updateTouch(0, ds.touchpadPrimary)
            updateTouch(1, ds.touchpadSecondary)
        }
        send(state)
    }

    /// Nút, cần, cò. Trục Y của chiaki theo SDL: đẩy xuống là dương (GameController ngược lại).
    static func apply(_ pad: GCExtendedGamepad, to s: inout ChiakiControllerState) {
        var b: UInt32 = 0
        func on(_ pressed: Bool?, _ button: ChiakiControllerButton) { if pressed == true { b |= button.rawValue } }
        on(pad.buttonA.isPressed, CHIAKI_CONTROLLER_BUTTON_CROSS)
        on(pad.buttonB.isPressed, CHIAKI_CONTROLLER_BUTTON_MOON)
        on(pad.buttonX.isPressed, CHIAKI_CONTROLLER_BUTTON_BOX)
        on(pad.buttonY.isPressed, CHIAKI_CONTROLLER_BUTTON_PYRAMID)
        on(pad.dpad.left.isPressed, CHIAKI_CONTROLLER_BUTTON_DPAD_LEFT)
        on(pad.dpad.right.isPressed, CHIAKI_CONTROLLER_BUTTON_DPAD_RIGHT)
        on(pad.dpad.up.isPressed, CHIAKI_CONTROLLER_BUTTON_DPAD_UP)
        on(pad.dpad.down.isPressed, CHIAKI_CONTROLLER_BUTTON_DPAD_DOWN)
        on(pad.leftShoulder.isPressed, CHIAKI_CONTROLLER_BUTTON_L1)
        on(pad.rightShoulder.isPressed, CHIAKI_CONTROLLER_BUTTON_R1)
        on(pad.leftThumbstickButton?.isPressed, CHIAKI_CONTROLLER_BUTTON_L3)
        on(pad.rightThumbstickButton?.isPressed, CHIAKI_CONTROLLER_BUTTON_R3)
        on(pad.buttonMenu.isPressed, CHIAKI_CONTROLLER_BUTTON_OPTIONS)
        on(pad.buttonOptions?.isPressed, CHIAKI_CONTROLLER_BUTTON_SHARE)
        on(pad.buttonHome?.isPressed, CHIAKI_CONTROLLER_BUTTON_PS)
        on((pad as? GCDualSenseGamepad)?.touchpadButton.isPressed, CHIAKI_CONTROLLER_BUTTON_TOUCHPAD)
        s.buttons = b
        s.l2_state = UInt8((pad.leftTrigger.value * 255).rounded())
        s.r2_state = UInt8((pad.rightTrigger.value * 255).rounded())
        s.left_x = axis(pad.leftThumbstick.xAxis.value)
        s.left_y = axis(-pad.leftThumbstick.yAxis.value)
        s.right_x = axis(pad.rightThumbstick.xAxis.value)
        s.right_y = axis(-pad.rightThumbstick.yAxis.value)
    }

    private static func axis(_ v: Float) -> Int16 {
        Int16((max(-1, min(1, v)) * 32767).rounded())
    }

    // shortcut: GameController không báo "ngón tay nhấc ra", coi (0,0) chính xác là không chạm;
    // một cú chạm đúng tâm tuyệt đối sẽ bị bỏ qua.
    private func updateTouch(_ slot: Int, _ finger: GCControllerDirectionPad) {
        let x = finger.xAxis.value, y = finger.yAxis.value
        guard x != 0 || y != 0 else {
            if let id = touchIDs[slot] { chiaki_controller_state_stop_touch(&state, UInt8(id)) }
            touchIDs[slot] = nil
            return
        }
        let px = UInt16((x + 1) / 2 * Self.touchpadMaxX), py = UInt16((1 - y) / 2 * Self.touchpadMaxY)
        if let id = touchIDs[slot] {
            chiaki_controller_state_set_touch_pos(&state, UInt8(id), px, py)
        } else {
            let id = chiaki_controller_state_start_touch(&state, px, py)
            touchIDs[slot] = id >= 0 ? id : nil
        }
    }
}
