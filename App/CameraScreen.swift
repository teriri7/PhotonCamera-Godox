import AVFoundation
import SwiftUI
import UIKit

struct CameraScreen: View {
    @ObservedObject var camera: RawCamera
    @ObservedObject var radio: GodoxLink
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("exposure.manual") private var manual = false
    @AppStorage("exposure.shutter") private var denominator = 15
    @AppStorage("exposure.iso") private var iso = 100
    @AppStorage("flash.enabled") private var flashEnabled = false
    @AppStorage("flash.radio") private var radioDelay = 15.0
    @AppStorage("flash.trim") private var trim = 0.0
    @AppStorage("flash.manual") private var manualFlash = false
    @AppStorage("flash.manualDelay") private var manualDelay = 75.0
    @AppStorage("raw.preferProRAW") private var preferProRAW = true
    @State private var showingSettings = false

    private let shutters = [4, 8, 15, 20, 25, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 500, 1000]
    private let sensitivities = [50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 640, 800, 1600, 3200]
    private let panelColor = Color(red: 0.11, green: 0.15, blue: 0.18)
    private var canCapture: Bool { camera.available && !camera.busy && !camera.applyingExposure }

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("神牛 RAW 相机").font(.title2.bold())
                    if flashEnabled {
                        Label(radio.ready ? "X3Pro 已连接" : "X3Pro 未连接", systemImage: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(radio.ready ? Color.accentColor : Color.orange)
                    }
                }
                Spacer()
                Button { showingSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .frame(width: 48, height: 48)
                        .background(panelColor, in: Circle())
                }
                .accessibilityLabel("引闪设置")
            }

            CameraPreview(session: camera.session, onFocus: camera.focus)
                .background(Color.black)
                .clipShape(.rect(cornerRadius: 20))
                .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.white.opacity(0.16)) }
                .accessibilityLabel("后置主摄取景")
                .layoutPriority(1)

            HStack(spacing: 8) {
                Button {
                    manual.toggle()
                } label: {
                    controlLabel(manual ? "M" : "AUTO", subtitle: "曝光")
                }
                .accessibilityLabel(manual ? "手动曝光" : "自动曝光")
                Menu {
                    ForEach(shutters, id: \.self) { value in
                        Button("1/\(value) 秒") { denominator = value; manual = true }
                    }
                } label: {
                    controlLabel(manual ? "1/\(denominator)" : "自动", subtitle: "快门")
                }
                Menu {
                    ForEach(sensitivities, id: \.self) { value in
                        Button("ISO \(value)") { iso = value; manual = true }
                    }
                } label: {
                    controlLabel(manual ? "\(iso)" : "自动", subtitle: "ISO")
                }
            }
            .buttonStyle(.plain)
            .disabled(camera.busy)

            Text(camera.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLiveRegion()

            HStack {
                Group {
                    if let file = camera.latestDNG {
                        ShareLink(item: file) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("分享最近的 DNG")
                    } else {
                        Image(systemName: "square.and.arrow.up").hidden().accessibilityHidden(true)
                    }
                }
                .frame(width: 48, height: 52)
                Spacer()
                Button(action: shoot) {
                    ZStack {
                        Circle().strokeBorder(.white.opacity(0.85), lineWidth: 2).frame(width: 68, height: 68)
                        Circle().fill(canCapture ? Color.accentColor : Color.gray).frame(width: 56, height: 56)
                        if camera.busy { ProgressView().tint(.black) }
                        else if flashEnabled { Image(systemName: "bolt.fill").foregroundStyle(.black) }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(flashEnabled ? "引闪拍摄 DNG" : "拍摄 DNG")
                .disabled(!canCapture)
                Spacer()
                Text(camera.formatLabel).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .lineLimit(2).multilineTextAlignment(.center).frame(width: 48, height: 52)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: 580)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.06, green: 0.08, blue: 0.10).ignoresSafeArea())
        .onAppear {
            camera.setProRAWPreference(preferProRAW)
            updateExposure()
            if scenePhase == .active { camera.resume() }
        }
        .onChange(of: scenePhase) { _, next in
            if next == .active { camera.resume() }
            if next == .background { camera.pause() }
        }
        .onChange(of: manual) { _, _ in updateExposure() }
        .onChange(of: denominator) { _, _ in updateExposure() }
        .onChange(of: iso) { _, _ in updateExposure() }
        .onChange(of: preferProRAW) { _, value in camera.setProRAWPreference(value) }
        .sheet(isPresented: $showingSettings) {
            FlashSettings(radio: radio, timing: camera.timingDescription, enabled: $flashEnabled,
                          radioDelay: $radioDelay, trim: $trim, manualFlash: $manualFlash, manualDelay: $manualDelay,
                          format: camera.formatLabel, canSwitchFormat: camera.supportsProRAW && camera.supportsBayerRAW,
                          preferProRAW: $preferProRAW)
        }
    }

    private func controlLabel(_ value: String, subtitle: String) -> some View {
        VStack(spacing: 4) {
            Text(subtitle).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.body.monospacedDigit().weight(.semibold)).foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(panelColor, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func updateExposure() { camera.setExposure(manual: manual, denominator: denominator, iso: iso) }

    private func shoot() {
        if flashEnabled && !radio.ready { showingSettings = true; return }
        camera.shoot(flash: .init(enabled: flashEnabled, radioMilliseconds: radioDelay,
                                  trimMilliseconds: trim, manualWriteMilliseconds: manualFlash ? manualDelay : nil))
    }
}

private struct FlashSettings: View {
    @ObservedObject var radio: GodoxLink
    let timing: String?
    @Binding var enabled: Bool
    @Binding var radioDelay: Double
    @Binding var trim: Double
    @Binding var manualFlash: Bool
    @Binding var manualDelay: Double
    let format: String
    let canSwitchFormat: Bool
    @Binding var preferProRAW: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var pin = "000000"
    @State private var selectedDevice: GodoxLink.Device?

    var body: some View {
        NavigationStack {
            Form {
                Section("照片格式") {
                    LabeledContent("当前输出", value: format)
                    if canSwitchFormat { Toggle("优先 Apple ProRAW", isOn: $preferProRAW) }
                    Text("两种 RAW 都保存为 DNG。Apple ProRAW 使用系统计算摄影，使用闪光灯时可用标准 Bayer RAW 对照同步效果。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("X3Pro 蓝牙") {
                    Text(radio.message).accessibilityLiveRegion()
                    if radio.ready || radio.busy {
                        Button(radio.ready ? "断开连接" : "取消连接", action: radio.disconnect)
                    }
                    if radio.ready {
                        Button("试闪", action: radio.testFlash)
                    } else if !radio.busy {
                        Button("扫描 X3Pro", action: radio.scan)
                    }
                    if !radio.ready {
                        ForEach(radio.devices) { device in
                            Button { selectedDevice = device } label: {
                                HStack {
                                    Text(device.name)
                                    Spacer()
                                    Text("\(device.rssi) dBm").monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                Section("快门联动") {
                    Toggle("快门联动引闪", isOn: $enabled)
                    Text("第一次可用 ISO 100 和 1/15 秒试拍。还没有该曝光的时序时，先拍一张记录时间，再查看 DNG 确认整幅出光。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let timing { Text(timing).font(.footnote).monospacedDigit() }
                }
                Section("同步微调") {
                    Toggle("手动填写发包时点", isOn: $manualFlash)
                    if manualFlash {
                        Stepper("提交快门后 \(Int(manualDelay)) ms", value: $manualDelay, in: 0...300, step: 1)
                    } else {
                        Stepper("估计无线链路 \(Int(radioDelay)) ms", value: $radioDelay, in: 0...120, step: 1)
                        Stepper("微调 \(Int(trim)) ms", value: $trim, in: -100...100, step: 1)
                        Text("负值提前发包，正值延后。以均匀墙面的 DNG 验证是否整幅出光。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("神牛引闪器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(item: $selectedDevice) { device in
                NavigationStack {
                    Form {
                        Section(device.name) {
                            SecureField("六位设备密码", text: $pin)
                                .keyboardType(.numberPad)
                                .textContentType(.password)
                            Button("连接") {
                                radio.connect(deviceID: device.id, pin: pin)
                                selectedDevice = nil
                            }
                            .disabled(!GodoxProtocol.validPIN(pin))
                        }
                    }
                    .navigationTitle("连接 X3Pro")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { selectedDevice = nil } } }
                }
            }
        }
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let onFocus: (CGPoint) -> Void

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView(frame: .zero)
        view.preview.session = session
        view.preview.videoGravity = .resizeAspectFill
        view.onFocus = onFocus
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        uiView.onFocus = onFocus
        uiView.setNeedsLayout()
    }
}

private final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    var onFocus: ((CGPoint) -> Void)?
    private let focusRing = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        focusRing.bounds = CGRect(x: 0, y: 0, width: 46, height: 46)
        focusRing.path = UIBezierPath(roundedRect: focusRing.bounds.insetBy(dx: 1, dy: 1), cornerRadius: 8).cgPath
        focusRing.fillColor = UIColor.clear.cgColor
        focusRing.strokeColor = UIColor(red: 0.57, green: 0.89, blue: 0.77, alpha: 1).cgColor
        focusRing.lineWidth = 2
        focusRing.opacity = 0
        layer.addSublayer(focusRing)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let connection = preview.connection, connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let point = tap.location(in: self)
        onFocus?(preview.captureDevicePointConverted(fromLayerPoint: point))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        focusRing.position = point
        CATransaction.commit()
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.toValue = 0
        animation.duration = 0.9
        focusRing.add(animation, forKey: "focus")
    }
}

private extension View {
    func accessibilityLiveRegion() -> some View {
        // A changing text element remains reachable as an ordinary VoiceOver status label.
        accessibilityAddTraits(.updatesFrequently)
    }
}
