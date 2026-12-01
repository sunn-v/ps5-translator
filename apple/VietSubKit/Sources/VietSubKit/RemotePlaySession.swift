import ChiakiLib
import CoreVideo
import Foundation

/// Phiên Remote Play: bọc `chiaki_session_*`, giải mã video bằng VideoToolbox, phát tiếng, nhận tay cầm.
/// Sự kiện và khung hình được gọi trên luồng của chiaki/VideoToolbox, không phải main.
public final class RemotePlaySession: @unchecked Sendable {
    public enum Event: Sendable {
        case connected
        /// `error` nil = dừng bình thường.
        case quit(error: String?)
    }

    public enum Quality: Sendable {
        case p1080fps60, p720fps30
        var preset: (ChiakiVideoResolutionPreset, ChiakiVideoFPSPreset) {
            self == .p1080fps60 ? (CHIAKI_VIDEO_RESOLUTION_PRESET_1080p, CHIAKI_VIDEO_FPS_PRESET_60)
                : (CHIAKI_VIDEO_RESOLUTION_PRESET_720p, CHIAKI_VIDEO_FPS_PRESET_30)
        }
    }

    private let session = UnsafeMutablePointer<ChiakiSession>.allocate(capacity: 1)
    private let opus = UnsafeMutablePointer<ChiakiOpusDecoder>.allocate(capacity: 1)
    private let audio = AudioOutput()
    private var gamepad: GamepadInput?
    private var inputEnabled = true
    private let onEvent: @Sendable (Event) -> Void
    private var decoder: VideoDecoder!
    private let lock = NSLock()
    private var closed = false

    public init(host: RegisteredHost, address: String, quality: Quality = .p1080fps60,
                onEvent: @escaping @Sendable (Event) -> Void,
                onFrame: @escaping @Sendable (CVPixelBuffer) -> Void) throws {
        guard host.registKey.count == Int(CHIAKI_SESSION_AUTH_SIZE), host.rpKey.count == 0x10 else {
            throw ChiakiError("Thông tin ghép máy hỏng, hãy đăng ký lại")
        }
        self.onEvent = onEvent

        var info = ChiakiConnectInfo()
        info.ps5 = chiaki_target_is_ps5(ChiakiTarget(rawValue: host.target))
        withUnsafeMutableBytes(of: &info.regist_key) { _ = host.registKey.copyBytes(to: $0) }
        withUnsafeMutableBytes(of: &info.morning) { _ = host.rpKey.copyBytes(to: $0) }
        let (res, fps) = quality.preset
        chiaki_connect_video_profile_preset(&info.video_profile, res, fps)
        // HEVC SDR trên PS5 (giải mã phần cứng, màu phụ đề ổn định cho OCR); PS4 chỉ có H.264.
        info.video_profile.codec = info.ps5 ? CHIAKI_CODEC_H265 : CHIAKI_CODEC_H264
        info.video_profile_auto_downgrade = true
        info.enable_keyboard = false
        info.enable_dualsense = false
        info.auto_regist = false
        info.packet_loss_max = 0.05 // mặc định của chiaki-ng
        info.enable_idr_on_fec_failure = true

        let err = address.withCString { addr in
            info.host = addr // session_init tự phân giải địa chỉ, không giữ con trỏ
            return chiaki_session_init(session, &info, chiakiLog)
        }
        guard err == CHIAKI_ERR_SUCCESS else {
            closed = true // init hỏng: deinit chỉ giải phóng bộ nhớ, không stop/join/fini
            throw ChiakiError("Khởi tạo phiên", err)
        }

        let me = Unmanaged.passUnretained(self).toOpaque()
        decoder = VideoDecoder(codec: info.video_profile.codec == CHIAKI_CODEC_H264 ? .h264 : .hevc,
                               onFrame: onFrame,
                               onError: { [unowned self] _ in chiaki_session_request_idr(self.session) })
        chiaki_session_set_event_cb(session, { event, user in
            let me = Unmanaged<RemotePlaySession>.fromOpaque(user!).takeUnretainedValue()
            me.handle(event!.pointee)
        }, me)
        chiaki_session_set_video_sample_cb(session, { buf, size, _, _, user in
            let me = Unmanaged<RemotePlaySession>.fromOpaque(user!).takeUnretainedValue()
            return me.decoder.decode(UnsafeBufferPointer(start: buf, count: size))
        }, me)

        // Âm thanh: Opus (chiaki giải) → PCM int16 xen kẽ → AVAudioEngine.
        chiaki_opus_decoder_init(opus, chiakiLog)
        chiaki_opus_decoder_set_cb(opus, { channels, rate, user in
            Unmanaged<RemotePlaySession>.fromOpaque(user!).takeUnretainedValue()
                .audio.configure(channels: Int(channels), rate: Double(rate))
        }, { pcm, frames, user in
            let me = Unmanaged<RemotePlaySession>.fromOpaque(user!).takeUnretainedValue()
            me.audio.push(UnsafeBufferPointer(start: pcm, count: frames * me.audioChannels))
        }, me)
        var sink = ChiakiAudioSink()
        chiaki_opus_decoder_get_sink(opus, &sink)
        chiaki_session_set_audio_sink(session, &sink)
    }

    private var audioChannels: Int { Int(opus.pointee.audio_header.channels) }

    deinit {
        close()
        session.deallocate()
        opus.deallocate()
    }

    public func start() throws {
        let err = chiaki_session_start(session)
        guard err == CHIAKI_ERR_SUCCESS else { throw ChiakiError("Kết nối", err) }
        DispatchQueue.main.async { [weak self] in // GameController chạy trên main
            guard let self else { return }
            let pad = GamepadInput { [weak self] state in self?.setController(state) }
            lock.withLock { if closed { pad.detach() } else { gamepad = pad } }
        }
    }

    private func setController(_ state: ChiakiControllerState) {
        var state = state
        lock.withLock { if !closed, inputEnabled { _ = chiaki_session_set_controller_state(session, &state) } }
    }

    /// Chế độ TV: người chơi cầm tay cầm nối thẳng PS5 và nghe tiếng TV → Mac tắt tiếng, không gửi tay cầm của Mac.
    public func setTVMode(_ on: Bool) {
        audio.setMuted(on)
        lock.withLock {
            inputEnabled = !on
            guard on, !closed else { return }
            var idle = ChiakiControllerState() // nhả mọi nút Mac đang giữ, kẻo PS5 tưởng vẫn bấm
            chiaki_controller_state_set_idle(&idle)
            _ = chiaki_session_set_controller_state(session, &idle)
        }
    }

    /// Dừng và giải phóng. Gọi được nhiều lần; không gọi từ trong callback `onEvent` (join chính luồng đó).
    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        if let pad = gamepad { DispatchQueue.main.async { pad.detach() } }
        gamepad = nil
        chiaki_session_stop(session)
        chiaki_session_join(session)
        decoder.flush()
        chiaki_session_fini(session)
        chiaki_opus_decoder_fini(opus)
        audio.stop()
    }

    private func handle(_ ev: ChiakiEvent) {
        switch ev.type {
        case CHIAKI_EVENT_CONNECTED:
            onEvent(.connected)
        case CHIAKI_EVENT_QUIT:
            let reason = ev.quit.reason
            guard chiaki_quit_reason_is_error(reason) else { return onEvent(.quit(error: nil)) }
            var msg = String(cString: chiaki_quit_reason_string(reason))
            if let extra = ev.quit.reason_str { msg += " — " + String(cString: extra) }
            onEvent(.quit(error: msg))
        case CHIAKI_EVENT_LOGIN_PIN_REQUEST:
            // shortcut: chưa có ô nhập passcode đăng nhập PS5; báo lỗi thay vì treo. Thêm khi có người cần.
            chiaki_session_stop(session)
            onEvent(.quit(error: "PS5 đang bật passcode đăng nhập — tắt nó trong Cài đặt → Người dùng và tài khoản"))
        default:
            break // rung, đèn, bàn phím ảo...: M2
        }
    }
}
