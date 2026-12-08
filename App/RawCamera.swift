import AVFoundation
import Combine
import Foundation

final class RawCamera: NSObject, ObservableObject {
    struct FlashOptions {
        let enabled: Bool
        let radioMilliseconds: Double
        let trimMilliseconds: Double
        let manualWriteMilliseconds: Double?
    }

    @Published private(set) var available = false
    @Published private(set) var busy = false
    @Published private(set) var applyingExposure = false
    @Published private(set) var message = "正在打开相机…"
    @Published private(set) var timingDescription: String?
    @Published private(set) var latestDNG: URL?
    @Published private(set) var formatLabel = "DNG"
    @Published private(set) var supportsProRAW = false
    @Published private(set) var supportsBayerRAW = false

    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let worker = DispatchQueue(label: "camera.godox.capture", qos: .userInitiated)
    private let radio: GodoxLink
    private var wantsRunning = false
    private var requestingPermission = false
    private var device: AVCaptureDevice?
    private var rawFormat: OSType?
    private var prefersProRAW = true
    private var shutterToken: UUID?
    private var active: PhotoDelegate?
    private var exposureRevision = 0
    private var exposureInFlight = false
    private var manual = false
    private var shutterSeconds = 1.0 / 15.0
    private var iso: Float = 100
    private var timing = FlashTiming()
    private var timingKey = ""

    init(radio: GodoxLink) {
        self.radio = radio
        super.init()
    }

    func resume() {
        worker.async {
            self.wantsRunning = true
            self.startIfAuthorized()
        }
    }

    func pause() {
        worker.async {
            self.wantsRunning = false
            if let token = self.shutterToken {
                self.radio.cancelFlash(token)
                if self.active == nil { self.finish(token) }
            }
            if self.session.isRunning { self.session.stopRunning() }
            DispatchQueue.main.async { self.available = false }
        }
    }

    private func startIfAuthorized() {
        guard wantsRunning else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureIfNeeded()
        case .notDetermined:
            guard !requestingPermission else { return }
            requestingPermission = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
                guard let self else { return }
                self.worker.async {
                    self.requestingPermission = false
                    if allowed { self.startIfAuthorized() }
                    else { self.show("请在 iOS 设置中允许相机权限") }
                }
            }
        default:
            show("请在 iOS 设置中允许相机权限")
        }
    }

    private func configureIfNeeded() {
        if device == nil {
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: camera) else {
                return show("未找到可用后置相机，请在 iPhone 真机上运行")
            }
            session.beginConfiguration()
            if session.canSetSessionPreset(.photo) { session.sessionPreset = .photo }
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                return show("无法配置后置相机")
            }
            session.addInput(input)
            guard session.canAddOutput(output) else {
                session.removeInput(input)
                session.commitConfiguration()
                return show("无法配置静态照片输出")
            }
            session.addOutput(output)
            output.isAppleProRAWEnabled = output.isAppleProRAWSupported
            output.maxPhotoQualityPrioritization = .balanced
            if output.isZeroShutterLagSupported { output.isZeroShutterLagEnabled = false }
            if let connection = output.connection(with: .video), connection.isVideoOrientationSupported {
                connection.videoOrientation = .portrait
            }
            session.commitConfiguration()
            device = camera
        }
        if !session.isRunning { session.startRunning() }
        resolveRawFormat()
        applyExposure()
        let canShoot = rawFormat != nil && session.isRunning
        DispatchQueue.main.async {
            self.available = canShoot
            self.message = canShoot ? "轻点画面对焦" : "当前后置相机未开放 RAW 输出"
        }
    }

    func setProRAWPreference(_ preferred: Bool) {
        worker.async {
            self.prefersProRAW = preferred
            if self.shutterToken == nil, self.session.isRunning { self.resolveRawFormat() }
        }
    }

    private func resolveRawFormat() {
        guard let device else { return }
        let formats = output.availableRawPhotoPixelFormatTypes
        let proRAW = formats.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat)
        let bayer = formats.first(where: AVCapturePhotoOutput.isBayerRAWPixelFormat)
        let chosen = prefersProRAW ? proRAW ?? bayer : bayer ?? proRAW
        if chosen != rawFormat {
            rawFormat = chosen
            timingKey = chosen.map { "opening-ios-\(ProcessInfo.processInfo.operatingSystemVersionString)-\(device.uniqueID)-\($0)" } ?? ""
            timing = FlashTiming(restoring: timingKey.isEmpty ? nil : UserDefaults.standard.data(forKey: timingKey))
            DispatchQueue.main.async { self.timingDescription = nil }
        }
        let label = chosen.map { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) ? "ProRAW" : "Bayer RAW" } ?? "DNG"
        let canCapture = chosen != nil && session.isRunning
        DispatchQueue.main.async {
            self.formatLabel = label
            self.supportsProRAW = proRAW != nil
            self.supportsBayerRAW = bayer != nil
            self.available = canCapture
        }
    }

    func setExposure(manual: Bool, denominator: Int, iso: Int) {
        worker.async {
            self.manual = manual
            self.shutterSeconds = 1.0 / Double(max(denominator, 1))
            self.iso = Float(iso)
            if self.active == nil { self.applyExposure() }
        }
    }

    private func applyExposure() {
        guard let device else { return }
        exposureRevision += 1
        let revision = exposureRevision
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if manual, device.isExposureModeSupported(.custom) {
                let format = device.activeFormat
                let seconds = min(max(shutterSeconds, format.minExposureDuration.seconds), format.maxExposureDuration.seconds)
                let sensitivity = min(max(iso, format.minISO), format.maxISO)
                setExposureBusy(true)
                device.setExposureModeCustom(duration: CMTime(seconds: seconds, preferredTimescale: 1_000_000_000), iso: sensitivity) { [weak self] _ in
                    guard let self else { return }
                    self.worker.async { if self.exposureRevision == revision { self.setExposureBusy(false) } }
                }
                worker.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, self.exposureRevision == revision, self.exposureInFlight else { return }
                    self.setExposureBusy(false)
                    self.show("手动曝光更新超时，请重新调整 ISO 或快门")
                }
            } else {
                if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                setExposureBusy(false)
            }
        } catch {
            setExposureBusy(false)
            show("曝光设置未能应用")
        }
    }

    private func setExposureBusy(_ value: Bool) {
        exposureInFlight = value
        DispatchQueue.main.async { self.applyingExposure = value }
    }

    func focus(at point: CGPoint) {
        worker.async {
            guard self.shutterToken == nil, let camera = self.device, camera.isFocusPointOfInterestSupported,
                  camera.isFocusModeSupported(.autoFocus) else { return }
            do {
                try camera.lockForConfiguration()
                defer { camera.unlockForConfiguration() }
                camera.focusPointOfInterest = point
                camera.focusMode = .autoFocus
                if !self.manual, camera.isExposurePointOfInterestSupported,
                   camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposurePointOfInterest = point
                    camera.exposureMode = .continuousAutoExposure
                }
            } catch { self.show("对焦请求未能提交") }
        }
    }

    func shoot(flash: FlashOptions) {
        worker.async {
            guard self.shutterToken == nil, self.wantsRunning, self.session.isRunning, self.rawFormat != nil else { return }
            if flash.enabled, (!self.manual || self.device?.exposureMode != .custom) {
                return self.show("使用外置闪光灯时，请开启手动曝光")
            }
            let token = UUID()
            self.shutterToken = token
            DispatchQueue.main.async { self.busy = true }
            self.awaitControls(token, flash: flash, until: .now() + 0.8)
        }
    }

    private func awaitControls(_ token: UUID, flash: FlashOptions, until: DispatchTime) {
        guard shutterToken == token, wantsRunning else { return }
        if exposureInFlight || device?.isAdjustingFocus == true {
            if DispatchTime.now() >= until {
                show("请等曝光和对焦稳定后再拍")
                finish(token)
            } else {
                worker.asyncAfter(deadline: .now() + 0.025) { [weak self] in
                    self?.awaitControls(token, flash: flash, until: until)
                }
            }
            return
        }
        submit(token, flash: flash)
    }

    private func submit(_ token: UUID, flash: FlashOptions) {
        guard let rawFormat, let device, output.connection(with: .video)?.isEnabled == true else { return finish(token) }
        let usesProRAW = AVCapturePhotoOutput.isAppleProRAWPixelFormat(rawFormat)
        let settings = AVCapturePhotoSettings(rawPixelFormatType: rawFormat)
        settings.photoQualityPrioritization = usesProRAW ? .balanced : .speed
        settings.flashMode = .off
        let exposure = device.exposureDuration.seconds
        let manualCapture = manual && device.exposureMode == .custom
        let clock = session.synchronizationClock ?? session.masterClock
        var requestedOnCameraClock = CMTime.invalid
        var flashStatus = flash.enabled ? "正在等待引闪" : ""
        let delegate = PhotoDelegate(onData: { [weak self] result in
            guard let self else { return }
            self.worker.async {
                guard self.shutterToken == token else { return }
                switch result {
                case let .success(packet):
                    if manualCapture, requestedOnCameraClock.isNumeric, packet.timestamp.isNumeric {
                        let delay = CMTimeSubtract(packet.timestamp, requestedOnCameraClock).seconds
                        if self.timing.record(exposure: exposure, captureDelay: delay) {
                            UserDefaults.standard.set(self.timing.serialized(), forKey: self.timingKey)
                            let text = String(format: "提交 → 照片时间戳 %.1f ms", delay * 1_000)
                            DispatchQueue.main.async { self.timingDescription = text }
                        }
                    }
                    self.save(packet.data, usesProRAW: usesProRAW, flashStatus: flashStatus)
                case .failure:
                    self.radio.cancelFlash(token)
                    self.show("相机未能交付可保存的 RAW 数据")
                }
            }
        }, onFinish: { [weak self] error in
            guard let self else { return }
            self.worker.async {
                guard self.shutterToken == token else { return }
                if error != nil {
                    self.radio.cancelFlash(token)
                    self.show("拍摄中断，请返回取景后重试")
                }
                self.finish(token)
            }
        })

        var plan: FlashTiming.Plan?
        if flash.enabled {
            if let manualDelay = flash.manualWriteMilliseconds, (0...300).contains(manualDelay) {
                plan = FlashTiming.Plan(dispatchAfter: manualDelay / 1_000, latestDispatch: manualDelay / 1_000 + 0.015)
            } else if clock == nil {
                flashStatus = "无法读取相机时钟，可在设置中手动校准发包时点"
            } else if timing.estimate(exposure: exposure) == nil {
                flashStatus = "本张用于记录当前快门的拍摄时序"
            } else {
                plan = timing.plan(exposure: exposure, radioMilliseconds: flash.radioMilliseconds, trimMilliseconds: flash.trimMilliseconds)
                if plan == nil { flashStatus = "估算时点超出范围，请放慢快门或微调" }
            }
        }
        active = delegate
        let submitTime = DispatchTime.now()
        if let clock { requestedOnCameraClock = CMClockGetTime(clock) }
        if let plan {
            radio.scheduleFlash(token: token, requestTime: submitTime, plan: plan) { [weak self] status in
                guard let self else { return }
                self.worker.async { if self.shutterToken == token { flashStatus = status } }
            }
        }
        output.capturePhoto(with: settings, delegate: delegate)
    }

    private func save(_ data: Data, usesProRAW: Bool, flashStatus: String) {
        do {
            let docs = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let folder = docs.appendingPathComponent("Captures", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyyMMdd_HHmmss_SSS"
            let suffix = UUID().uuidString.prefix(6)
            let prefix = usesProRAW ? "Godox_ProRAW" : "Godox_RAW"
            let file = folder.appendingPathComponent("\(prefix)_\(format.string(from: Date()))_\(suffix).dng")
            try data.write(to: file, options: .atomic)
            DispatchQueue.main.async {
                self.latestDNG = file
                let saved = usesProRAW ? "Apple ProRAW 已保存" : "Bayer DNG 已保存"
                self.message = flashStatus.isEmpty ? saved : "\(saved) · \(flashStatus)"
            }
        } catch { show("无法保存 DNG，请检查 iPhone 存储空间") }
    }

    private func finish(_ token: UUID) {
        guard shutterToken == token else { return }
        // A pending command must never flash after the camera has finished or been interrupted.
        radio.cancelFlash(token)
        shutterToken = nil
        active = nil
        if session.isRunning && wantsRunning { resolveRawFormat() }
        DispatchQueue.main.async { self.busy = false }
    }

    private func show(_ text: String) { DispatchQueue.main.async { self.message = text } }
}

private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    struct Packet { let data: Data; let timestamp: CMTime }
    enum CaptureError: Error { case missingRaw }

    let onData: (Result<Packet, Error>) -> Void
    let onFinish: (Error?) -> Void

    init(onData: @escaping (Result<Packet, Error>) -> Void, onFinish: @escaping (Error?) -> Void) {
        self.onData = onData
        self.onFinish = onFinish
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { return onData(.failure(error)) }
        guard photo.isRawPhoto, let data = photo.fileDataRepresentation(), !data.isEmpty else {
            return onData(.failure(CaptureError.missingRaw))
        }
        onData(.success(Packet(data: data, timestamp: photo.timestamp)))
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        onFinish(error)
    }
}
