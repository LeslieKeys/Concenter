import SwiftData
import SwiftUI
#if os(iOS)
import AVFoundation
import UIKit
#endif

// MARK: - Camera Barcode / Traceability Code Scanner

#if os(iOS)
struct BarcodeScannerView: UIViewControllerRepresentable {
    var isScanning: Bool
    var isTorchOn: Bool
    var onCodeScanned: (String) -> Void
    var onCameraError: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerViewController {
        let controller = ScannerViewController()
        controller.onCodeScanned = onCodeScanned
        controller.onCameraError = onCameraError
        return controller
    }

    func updateUIViewController(_ uiViewController: ScannerViewController, context: Context) {
        uiViewController.onCodeScanned = onCodeScanned
        uiViewController.onCameraError = onCameraError
        uiViewController.setScanning(isScanning)
        uiViewController.setTorch(isTorchOn)
    }

    final class ScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onCodeScanned: ((String) -> Void)?
        var onCameraError: ((String) -> Void)?

        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.leslie.concenter.barcode.scanner")
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var isConfigured = false
        private var shouldScan = true
        private var lastScannedCode: String?
        private var lastScannedAt: Date = .distantPast

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            checkCameraAuthorizationAndSetup()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            startSessionIfNeeded()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            stopSession()
        }

        func setScanning(_ active: Bool) {
            shouldScan = active
            if active {
                startSessionIfNeeded()
            }
        }

        func setTorch(_ enabled: Bool) {
            sessionQueue.async {
                guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
                do {
                    try device.lockForConfiguration()
                    device.torchMode = enabled ? .on : .off
                    device.unlockForConfiguration()
                } catch {}
            }
        }

        private func checkCameraAuthorizationAndSetup() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configureSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted {
                            self?.configureSession()
                        } else {
                            self?.onCameraError?("未开启相机权限，请在系统设置中允许 Concenter 使用相机，或直接手动输入追溯码。")
                        }
                    }
                }
            default:
                DispatchQueue.main.async { [weak self] in
                    self?.onCameraError?("相机权限被拒绝，请在系统设置中开启，或使用下方手动输入。")
                }
            }
        }

        private func configureSession() {
            sessionQueue.async { [weak self] in
                guard let self, !self.isConfigured else { return }
                self.session.beginConfiguration()
                self.session.sessionPreset = .high

                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        self.onCameraError?("当前设备无可用后置摄像头，请手动输入 20 位药品追溯码。")
                    }
                    return
                }
                self.session.addInput(input)

                let metadataOutput = AVCaptureMetadataOutput()
                guard self.session.canAddOutput(metadataOutput) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        self.onCameraError?("无法初始化条码识别引擎，请手动输入追溯码。")
                    }
                    return
                }
                self.session.addOutput(metadataOutput)
                metadataOutput.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)

                let desiredTypes: [AVMetadataObject.ObjectType] = [
                    .code128, .ean13, .ean8, .code39, .qr, .dataMatrix
                ]
                metadataOutput.metadataObjectTypes = desiredTypes.filter {
                    metadataOutput.availableMetadataObjectTypes.contains($0)
                }

                self.session.commitConfiguration()
                self.isConfigured = true

                DispatchQueue.main.async {
                    let preview = AVCaptureVideoPreviewLayer(session: self.session)
                    preview.videoGravity = .resizeAspectFill
                    preview.frame = self.view.bounds
                    self.view.layer.insertSublayer(preview, at: 0)
                    self.previewLayer = preview
                    self.startSessionIfNeeded()
                }
            }
        }

        private func startSessionIfNeeded() {
            sessionQueue.async { [weak self] in
                guard let self, self.isConfigured, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        }

        private func stopSession() {
            sessionQueue.async { [weak self] in
                guard let self, self.session.isRunning else { return }
                self.session.stopRunning()
            }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard shouldScan,
                  let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = readable.stringValue, !value.isEmpty else { return }
            let now = Date()
            if value == lastScannedCode && now.timeIntervalSince(lastScannedAt) < 2.0 {
                return
            }
            lastScannedCode = value
            lastScannedAt = now
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            onCodeScanned?(value)
        }
    }
}
#endif

// MARK: - Scan & Traceability Stock-In Sheet

struct DrugTraceScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \LocalDrug.name) private var allDrugs: [LocalDrug]
    @Query(sort: \LocalTraceRecord.scannedAt, order: .reverse) private var allTraceRecords: [LocalTraceRecord]

    var preselectedDrug: LocalDrug? = nil

    @State private var manualCode = ""
    @State private var scannedCode = ""
    @State private var isScanning = true
    @State private var isTorchOn = false
    @State private var cameraError: String?

    @State private var isLookingUp = false
    @State private var lookupStatus: String?
    @State private var lookupError: String?
    @State private var remoteInfo: DrugTraceInfo?
    @State private var duplicateRecord: LocalTraceRecord?

    // Editable stock-in confirmation fields
    @State private var createNewDrug = false
    @State private var selectedDrugID: Int?
    @State private var newDrugName = ""
    @State private var newDrugSpec = ""
    @State private var newDrugForm = ""
    @State private var quantityText = "1"
    @State private var unitText = "片"
    @State private var batchNoText = ""
    @State private var produceDateText = ""
    @State private var expireDateText = ""
    @State private var factoryNameText = ""
    @State private var approvalNoText = ""
    @State private var pkgSpecText = ""

    @State private var successBanner: String?
    @State private var saveError: String?

    private var activeDrugs: [LocalDrug] {
        allDrugs.filter { $0.deletedAt == nil }
    }

    private var selectedDrug: LocalDrug? {
        guard let selectedDrugID else { return nil }
        return activeDrugs.first { $0.id == selectedDrugID }
    }

    private var aliHealthConfigured: Bool {
        AliHealthTraceConfig.load().isConfigured
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if let successBanner {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(successBanner)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Button("继续扫下一盒") {
                                resetForNextScan()
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(14)
                        .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.green.opacity(0.35), lineWidth: 1))
                    }

                    scannerCard

                    manualEntryCard

                    if !scannedCode.isEmpty {
                        resultAndStockInCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .navigationTitle("扫码入库与溯源")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if let preselectedDrug, selectedDrugID == nil {
                    selectedDrugID = preselectedDrug.id
                    if let pack = preselectedDrug.packSize, pack > 0 {
                        quantityText = DrugTraceHelper.formatQuantity(pack)
                    }
                    unitText = DrugTraceHelper.defaultUnit(for: preselectedDrug)
                }
            }
        }
    }

    @ViewBuilder
    private var scannerCard: some View {
        #if os(iOS)
        ZStack {
            if let cameraError {
                VStack(spacing: 10) {
                    Image(systemName: "camera.fill")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text(cameraError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 200)
                .padding()
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            } else {
                BarcodeScannerView(
                    isScanning: isScanning,
                    isTorchOn: isTorchOn,
                    onCodeScanned: { code in
                        handleScannedCode(code)
                    },
                    onCameraError: { err in
                        cameraError = err
                    }
                )
                .frame(height: 230)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isScanning ? Color.white.opacity(0.85) : Color.green, lineWidth: 2)
                            .frame(width: 240, height: 110)

                        VStack {
                            HStack {
                                Label(isScanning ? "对准药盒上的 20 位药品追溯码" : "已识别条码", systemImage: "barcode.viewfinder")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.55), in: Capsule())
                                Spacer()
                                Button {
                                    isTorchOn.toggle()
                                } label: {
                                    Image(systemName: isTorchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(isTorchOn ? .yellow : .white)
                                        .padding(8)
                                        .background(.black.opacity(0.55), in: Circle())
                                }
                                .accessibilityLabel(isTorchOn ? "关闭手电筒" : "打开手电筒")
                            }
                            Spacer()
                            if !isScanning {
                                Button("重新扫码") {
                                    resetForNextScan()
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: Capsule())
                            }
                        }
                        .padding(12)
                    }
                )
            }
        }
        #else
        VStack(spacing: 8) {
            Image(systemName: "barcode.viewfinder")
                .font(.largeTitle)
                .foregroundStyle(.teal)
            Text("macOS 端请直接在下方输入或粘贴 20 位药品追溯码")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(14)
        .concenterGlassCard(tint: .teal)
        #endif
    }

    private var manualEntryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("手动输入 / 粘贴追溯码")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(aliHealthConfigured ? "已连接阿里健康码上放心" : "本地智能匹配模式")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(aliHealthConfigured ? .green : .secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((aliHealthConfigured ? Color.green : Color.secondary).opacity(0.12), in: Capsule())
            }
            HStack(spacing: 10) {
                TextField("输入 20 位药品追溯码或商品条码", text: $manualCode)
                    #if os(iOS)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onSubmit {
                        handleScannedCode(manualCode)
                    }
                Button("查询") {
                    handleScannedCode(manualCode)
                }
                .buttonStyle(.borderedProminent)
                .disabled(manualCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLookingUp)
            }
        }
        .padding(14)
        .concenterGlassCard(tint: .teal)
    }

    private var resultAndStockInCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Trace code header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("药品追溯码")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(scannedCode)
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                }
                Spacer()
                if isLookingUp {
                    ProgressView()
                        .controlSize(.small)
                } else if DrugTraceHelper.isChina20DigitTraceCode(scannedCode) {
                    Text("20位国药追溯码")
                        .concenterTag(color: .teal)
                }
            }

            if let duplicate = duplicateRecord {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("该追溯码已于 \(duplicate.scannedAt.formatted(date: .abbreviated, time: .shortened)) 入库过")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text("历史记录：\(duplicate.drugName)（+\(DrugTraceHelper.formatQuantity(duplicate.addedQuantity))\(duplicate.unit)）。为防止重复增加库存，同一盒药不可重复入库。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            if let lookupStatus {
                Label(lookupStatus, systemImage: "checkmark.seal.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if let lookupError {
                Label(lookupError, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if duplicateRecord == nil {
                Divider()

                // Drug matching section
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("作为新药品加入药品库", isOn: $createNewDrug)
                        .font(.subheadline.weight(.medium))

                    if createNewDrug {
                        VStack(spacing: 10) {
                            TextField("药品名称（必填）", text: $newDrugName)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            HStack(spacing: 10) {
                                TextField("规格（如 10mg*14片）", text: $newDrugSpec)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                TextField("剂型（如 片剂）", text: $newDrugForm)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    } else {
                        HStack {
                            Text("匹配药品")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("选择药品", selection: $selectedDrugID) {
                                Text("请选择药品").tag(Int?.none)
                                ForEach(activeDrugs) { drug in
                                    Text(drug.displayName).tag(Int?.some(drug.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .onChange(of: selectedDrugID) { _, newValue in
                                if let id = newValue, let drug = activeDrugs.first(where: { $0.id == id }) {
                                    applyDefaults(from: drug)
                                }
                            }
                        }
                        if let drug = selectedDrug {
                            HStack(spacing: 8) {
                                Text("当前库存：\(DrugTraceHelper.formatQuantity(drug.remainingStock ?? 0)) \(DrugTraceHelper.defaultUnit(for: drug))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let qty = Double(quantityText), qty > 0 {
                                    Text("→ 入库后：\(DrugTraceHelper.formatQuantity((drug.remainingStock ?? 0) + qty)) \(unitText)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                    }
                }

                // Quantity & Unit
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("本次入库数量（每盒装量）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("如 14 或 30", text: $quantityText)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("单位")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("片/粒/袋", text: $unitText)
                            .frame(width: 84)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }

                // Batch & Expiry details
                DisclosureGroup("批次与溯源详情（选填 / 自动填充）") {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            TextField("批号（如 250301）", text: $batchNoText)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            TextField("有效期至（YYYY-MM-DD）", text: $expireDateText)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        HStack(spacing: 10) {
                            TextField("生产日期（YYYY-MM-DD）", text: $produceDateText)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            TextField("包装规格（如 14片/盒）", text: $pkgSpecText)
                                .padding(.horizontal, 10).padding(.vertical, 8)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        TextField("生产企业", text: $factoryNameText)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        TextField("国药准字 / 批准文号", text: $approvalNoText)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .font(.subheadline)
                    .padding(.top, 8)
                }
                .font(.subheadline.weight(.medium))

                if let saveError {
                    Text(saveError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Button {
                    confirmStockIn()
                } label: {
                    Label("确认入库并记录溯源", systemImage: "plus.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isLookingUp || (!createNewDrug && selectedDrugID == nil) || (createNewDrug && newDrugName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(16)
        .concenterGlassCard(tint: .teal)
    }

    private func resetForNextScan() {
        scannedCode = ""
        manualCode = ""
        remoteInfo = nil
        duplicateRecord = nil
        lookupStatus = nil
        lookupError = nil
        saveError = nil
        successBanner = nil
        batchNoText = ""
        produceDateText = ""
        expireDateText = ""
        factoryNameText = ""
        approvalNoText = ""
        pkgSpecText = ""
        isScanning = true
    }

    private func applyDefaults(from drug: LocalDrug) {
        if let pack = drug.packSize, pack > 0 {
            quantityText = DrugTraceHelper.formatQuantity(pack)
        } else if let parsed = DrugTraceHelper.parsePackSpec(nil, specification: drug.specification, dosageForm: drug.dosageForm).quantity {
            quantityText = DrugTraceHelper.formatQuantity(parsed)
        }
        unitText = DrugTraceHelper.defaultUnit(for: drug)
        if approvalNoText.isEmpty, let approval = drug.approvalNumber { approvalNoText = approval }
        if factoryNameText.isEmpty, let company = drug.companyCN { factoryNameText = company }
    }

    private func handleScannedCode(_ raw: String) {
        let code = DrugTraceHelper.normalizeCode(raw)
        guard !code.isEmpty else {
            lookupError = DrugTraceError.invalidCode.localizedDescription
            return
        }
        scannedCode = code
        manualCode = code
        isScanning = false
        successBanner = nil
        saveError = nil
        lookupStatus = nil
        lookupError = nil
        remoteInfo = nil

        // 1. Check duplicate traceCode
        if let existing = allTraceRecords.first(where: { $0.traceCode == code && $0.deletedAt == nil }) {
            duplicateRecord = existing
            return
        }
        duplicateRecord = nil

        // 2. Query AliHealth API if configured, else local match
        let config = AliHealthTraceConfig.load()
        if config.isConfigured {
            isLookingUp = true
            Task {
                do {
                    let info = try await AliHealthTraceClient.queryCodeDetail(code: code, config: config)
                    await MainActor.run {
                        isLookingUp = false
                        remoteInfo = info
                        applyRemoteInfo(info)
                        lookupStatus = "已通过阿里健康（码上放心）自动解析药品与包装信息"
                    }
                } catch {
                    await MainActor.run {
                        isLookingUp = false
                        lookupError = error.localizedDescription
                        performLocalMatchOnly(code: code)
                    }
                }
            }
        } else {
            lookupError = "未配置阿里健康 API（可在「设置 → 追溯码 API」配置），已使用本地前缀自动匹配。"
            performLocalMatchOnly(code: code)
        }
    }

    private func applyRemoteInfo(_ info: DrugTraceInfo) {
        if let batch = info.batchNo { batchNoText = batch }
        if let prod = info.produceDate { produceDateText = prod }
        if let exp = info.expireDate { expireDateText = exp }
        if let factory = info.factoryName { factoryNameText = factory }
        if let approval = info.approvalNumber { approvalNoText = approval }
        if let pkg = info.pkgSpec { pkgSpecText = pkg }
        if let qty = info.parsedPackSize, qty > 0 {
            quantityText = DrugTraceHelper.formatQuantity(qty)
        }
        if let unit = info.parsedUnit, !unit.isEmpty {
            unitText = unit
        }

        if let matched = DrugTraceHelper.matchLocalDrug(code: info.traceCode, remoteInfo: info, in: activeDrugs) {
            createNewDrug = false
            selectedDrugID = matched.id
            if info.parsedPackSize == nil {
                applyDefaults(from: matched)
            }
        } else if let name = info.drugName, !name.isEmpty {
            createNewDrug = true
            newDrugName = name
            newDrugSpec = info.specification ?? info.pkgSpec ?? ""
            newDrugForm = info.dosageForm ?? ""
        } else {
            performLocalMatchOnly(code: info.traceCode)
        }
    }

    private func performLocalMatchOnly(code: String) {
        if let matched = DrugTraceHelper.matchLocalDrug(code: code, remoteInfo: nil, in: activeDrugs) {
            createNewDrug = false
            selectedDrugID = matched.id
            applyDefaults(from: matched)
            lookupStatus = "已根据本地药品库自动匹配：\(matched.displayName)"
        } else if let preselectedDrug {
            createNewDrug = false
            selectedDrugID = preselectedDrug.id
            applyDefaults(from: preselectedDrug)
        } else if activeDrugs.isEmpty {
            createNewDrug = true
        }
    }

    private func confirmStockIn() {
        let cleanedQty = quantityText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let addedQty = Double(cleanedQty), addedQty.isFinite, addedQty > 0 else {
            saveError = "请输入大于 0 的有效入库数量。"
            return
        }
        let unit = unitText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "份" : unitText.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix7 = DrugTraceHelper.tracePrefix7(scannedCode)

        let targetDrug: LocalDrug
        if createNewDrug {
            let trimmedName = newDrugName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                saveError = "请填写药品名称。"
                return
            }
            let nextID = (allDrugs.map(\.id).max() ?? 0) + 1
            let newDrug = LocalDrug(
                id: nextID,
                name: trimmedName,
                tradeName: remoteInfo?.tradeName,
                approvalNumber: approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                companyCN: factoryNameText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                dosageForm: newDrugForm.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                specification: newDrugSpec.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                drugCode: prefix7 ?? scannedCode,
                remainingStock: addedQty,
                lowStockThreshold: max(5, (addedQty * 0.2).rounded()),
                packSize: addedQty,
                stockUnit: unit,
                updatedAt: .now
            )
            context.insert(newDrug)
            targetDrug = newDrug
        } else {
            guard let drug = selectedDrug else {
                saveError = "请选择要入库的药品。"
                return
            }
            let current = (drug.remainingStock?.isFinite == true) ? (drug.remainingStock ?? 0) : 0
            drug.remainingStock = ((current + addedQty) * 100).rounded() / 100
            if drug.packSize == nil || (drug.packSize ?? 0) <= 0 {
                drug.packSize = addedQty
            }
            if (drug.stockUnit ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                drug.stockUnit = unit
            }
            if (drug.drugCode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                drug.drugCode = prefix7 ?? scannedCode
            }
            if (drug.approvalNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let approval = approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                drug.approvalNumber = approval
            }
            drug.updatedAt = .now
            targetDrug = drug
        }

        // Upsert trace record (handles previously soft-deleted traceCode cleanly)
        if let existingSoftDeleted = allTraceRecords.first(where: { $0.traceCode == scannedCode }) {
            existingSoftDeleted.drugID = targetDrug.id
            existingSoftDeleted.drugName = targetDrug.displayName
            existingSoftDeleted.specification = targetDrug.specification ?? newDrugSpec
            existingSoftDeleted.pkgSpec = pkgSpecText.trimmingCharacters(in: .whitespacesAndNewlines)
            existingSoftDeleted.addedQuantity = addedQty
            existingSoftDeleted.unit = unit
            existingSoftDeleted.batchNo = batchNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            existingSoftDeleted.produceDate = produceDateText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            existingSoftDeleted.expireDate = expireDateText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            existingSoftDeleted.factoryName = factoryNameText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            existingSoftDeleted.approvalNumber = approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            existingSoftDeleted.source = remoteInfo?.source ?? "local"
            existingSoftDeleted.scannedAt = .now
            existingSoftDeleted.updatedAt = .now
            existingSoftDeleted.deletedAt = nil
        } else {
            let record = LocalTraceRecord(
                traceCode: scannedCode,
                drugID: targetDrug.id,
                drugName: targetDrug.displayName,
                specification: targetDrug.specification ?? newDrugSpec,
                pkgSpec: pkgSpecText.trimmingCharacters(in: .whitespacesAndNewlines),
                addedQuantity: addedQty,
                unit: unit,
                batchNo: batchNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                produceDate: produceDateText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                expireDate: expireDateText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                factoryName: factoryNameText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                approvalNumber: approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                source: remoteInfo?.source ?? "local",
                scannedAt: .now,
                updatedAt: .now
            )
            context.insert(record)
        }

        do {
            try context.save()
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
            let totalStr = DrugTraceHelper.formatQuantity(targetDrug.remainingStock ?? addedQty)
            successBanner = "已入库「\(targetDrug.name)」+\(DrugTraceHelper.formatQuantity(addedQty))\(unit)，当前余量 \(totalStr)\(unit)"
            scannedCode = ""
            manualCode = ""
            saveError = nil
        } catch {
            saveError = "保存失败：\(error.localizedDescription)"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

// MARK: - Detailed Stock & Traceability Management View

struct StockManagementView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LocalDrug.name) private var allDrugs: [LocalDrug]
    @Query(sort: \LocalSchedule.reminderTime) private var allSchedules: [LocalSchedule]
    @Query(sort: \LocalTraceRecord.scannedAt, order: .reverse) private var allTraceRecords: [LocalTraceRecord]

    enum Segment: String, CaseIterable, Identifiable {
        case overview = "库存概览"
        case alerts = "预警与临期"
        case traces = "溯源记录"
        var id: String { rawValue }
    }

    @State private var segment: Segment = .overview
    @State private var searchText = ""
    @State private var showScanner = false
    @State private var scannerDrug: LocalDrug?
    @State private var editingStockDrug: LocalDrug?
    @State private var editStockValue = ""
    @State private var editThresholdValue = ""
    @State private var editPackSizeValue = ""
    @State private var editUnitValue = ""

    private var activeDrugs: [LocalDrug] {
        allDrugs.filter { $0.deletedAt == nil }
    }

    private var activeTraces: [LocalTraceRecord] {
        allTraceRecords.filter { $0.deletedAt == nil }
    }

    private var lowStockDrugs: [LocalDrug] {
        activeDrugs.filter(\.isLowStock)
    }

    private var expiringTraces: [LocalTraceRecord] {
        activeTraces.filter { $0.isExpired || $0.isExpiringSoon }
    }

    private var filteredDrugs: [LocalDrug] {
        let base = activeDrugs.sorted { a, b in
            if a.isLowStock != b.isLowStock { return a.isLowStock }
            let aHasStock = a.remainingStock != nil
            let bHasStock = b.remainingStock != nil
            if aHasStock != bHasStock { return aHasStock }
            return a.name < b.name
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(q) ||
            ($0.tradeName?.localizedCaseInsensitiveContains(q) ?? false) ||
            ($0.drugCode?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    private var filteredTraces: [LocalTraceRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return activeTraces }
        return activeTraces.filter {
            $0.traceCode.localizedCaseInsensitiveContains(q) ||
            $0.drugName.localizedCaseInsensitiveContains(q) ||
            ($0.batchNo?.localizedCaseInsensitiveContains(q) ?? false) ||
            ($0.factoryName?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                summaryStrip

                Picker("视图", selection: $segment) {
                    ForEach(Segment.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)

                switch segment {
                case .overview:
                    overviewSection
                case .alerts:
                    alertsSection
                case .traces:
                    tracesSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .navigationTitle("库存与溯源")
        .searchable(text: $searchText, prompt: "搜索药品名、追溯码或批号")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    scannerDrug = nil
                    showScanner = true
                } label: {
                    Label("扫码入库", systemImage: "barcode.viewfinder")
                }
            }
        }
        .sheet(isPresented: $showScanner) {
            DrugTraceScanSheet(preselectedDrug: scannerDrug)
        }
        .sheet(item: $editingStockDrug) { drug in
            stockEditorSheet(for: drug)
        }
    }

    private var summaryStrip: some View {
        HStack(spacing: 10) {
            metricTile(title: "在管药品", value: "\(activeDrugs.filter { $0.remainingStock != nil }.count)", tint: .teal)
            metricTile(title: "低库存", value: "\(lowStockDrugs.count)", tint: lowStockDrugs.isEmpty ? .green : .orange)
            metricTile(title: "临期/过期", value: "\(expiringTraces.count)", tint: expiringTraces.isEmpty ? .green : .red)
            metricTile(title: "溯源盒数", value: "\(activeTraces.count)", tint: .indigo)
        }
    }

    private func metricTile(title: String, value: String, tint: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .foregroundStyle(tint)
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(10)
        .concenterGlassCard(tint: tint)
    }

    @ViewBuilder
    private var overviewSection: some View {
        if filteredDrugs.isEmpty {
            ContentUnavailableView("暂无药品库存", systemImage: "shippingbox", description: Text("点击右上角扫码按钮，扫药盒追溯码即可自动建档入库。"))
                .padding(.top, 24)
        } else {
            LazyVStack(spacing: 12) {
                ForEach(filteredDrugs) { drug in
                    drugStockCard(drug)
                }
            }
        }
    }

    private func drugStockCard(_ drug: LocalDrug) -> some View {
        let unit = DrugTraceHelper.defaultUnit(for: drug)
        let daysLeft = DrugTraceHelper.estimatedDaysRemaining(for: drug, schedules: allSchedules)
        let latestTrace = activeTraces.first(where: { $0.drugID == drug.id })

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: DosageFormIcon.symbol(drug.dosageForm))
                    .font(.title3)
                    .foregroundStyle(drug.isLowStock ? .orange : .teal)
                    .frame(width: 36, height: 36)
                    .background((drug.isLowStock ? Color.orange : Color.teal).opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(drug.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if drug.isLowStock {
                            Text("余量不足")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                        }
                    }
                    HStack(spacing: 8) {
                        if let spec = drug.specification, !spec.isEmpty {
                            Text(spec)
                        }
                        if let pack = drug.packSize, pack > 0 {
                            Text("每盒 \(DrugTraceHelper.formatQuantity(pack))\(unit)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    if let stock = drug.remainingStock {
                        Text("\(DrugTraceHelper.formatQuantity(stock)) \(unit)")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(drug.isLowStock ? .orange : .primary)
                    } else {
                        Text("未设库存")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    if let daysLeft {
                        Text("约可用 \(Int(daysLeft.rounded(.down))) 天")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(daysLeft <= 7 ? .orange : .green)
                    }
                }
            }

            if let trace = latestTrace, let exp = trace.expireDate, !exp.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: trace.isExpired ? "exclamationmark.octagon.fill" : (trace.isExpiringSoon ? "clock.badge.exclamationmark" : "checkmark.shield"))
                        .font(.caption2)
                    Text("最近批号 \(trace.batchNo ?? "—") · 有效期至 \(exp)")
                        .font(.caption2)
                }
                .foregroundStyle(trace.isExpired ? .red : (trace.isExpiringSoon ? .orange : .secondary))
            }

            HStack(spacing: 8) {
                Button {
                    scannerDrug = drug
                    showScanner = true
                } label: {
                    Label("扫码补货", systemImage: "barcode.viewfinder")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let pack = drug.packSize, pack > 0 {
                    Button {
                        quickAdjustStock(drug, delta: pack)
                    } label: {
                        Text("+1盒(\(DrugTraceHelper.formatQuantity(pack)))")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer()

                Button("调整") {
                    beginEditingStock(drug)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .padding(14)
        .concenterGlassCard(tint: drug.isLowStock ? .orange : .teal)
    }

    @ViewBuilder
    private var alertsSection: some View {
        if lowStockDrugs.isEmpty && expiringTraces.isEmpty {
            ContentUnavailableView("库存状态良好", systemImage: "checkmark.seal.fill", description: Text("当前没有低库存药品，也没有 30 天内临期或已过期的溯源批次。"))
                .padding(.top, 24)
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if !lowStockDrugs.isEmpty {
                    Text("低库存预警（\(lowStockDrugs.count)）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    ForEach(lowStockDrugs) { drug in
                        drugStockCard(drug)
                    }
                }
                if !expiringTraces.isEmpty {
                    Text("临期 / 已过期批次（\(expiringTraces.count)）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                    ForEach(expiringTraces, id: \.traceCode) { record in
                        traceRecordRow(record)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tracesSection: some View {
        if filteredTraces.isEmpty {
            ContentUnavailableView("暂无追溯码记录", systemImage: "qrcode.viewfinder", description: Text("扫描药盒上的 20 位药品追溯码后，将自动记录批次、有效期与入库时间。"))
                .padding(.top, 24)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(filteredTraces, id: \.traceCode) { record in
                    traceRecordRow(record)
                }
            }
        }
    }

    private func traceRecordRow(_ record: LocalTraceRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.drugName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("+\(DrugTraceHelper.formatQuantity(record.addedQuantity)) \(record.unit)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.green)
            }
            HStack(spacing: 8) {
                Text(record.traceCode)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer()
                Text(record.source == "alihealth" ? "码上放心" : "本地匹配")
                    .concenterTag(color: record.source == "alihealth" ? .green : .teal)
            }
            HStack(spacing: 10) {
                if let batch = record.batchNo, !batch.isEmpty {
                    Text("批号：\(batch)")
                }
                if let exp = record.expireDate, !exp.isEmpty {
                    Text("效期：\(exp)")
                        .foregroundStyle(record.isExpired ? .red : (record.isExpiringSoon ? .orange : .secondary))
                }
                Spacer()
                Text(record.scannedAt.formatted(date: .abbreviated, time: .shortened))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .concenterGlassCard(tint: record.isExpired ? .red : (record.isExpiringSoon ? .orange : .teal))
        .contextMenu {
            Button(role: .destructive) {
                record.deletedAt = .now
                record.updatedAt = .now
                try? context.save()
            } label: {
                Label("删除此溯源记录", systemImage: "trash")
            }
        }
    }

    private func quickAdjustStock(_ drug: LocalDrug, delta: Double) {
        let current = (drug.remainingStock?.isFinite == true) ? (drug.remainingStock ?? 0) : 0
        drug.remainingStock = max(0, ((current + delta) * 100).rounded() / 100)
        drug.updatedAt = .now
        try? context.save()
    }

    private func beginEditingStock(_ drug: LocalDrug) {
        editStockValue = drug.remainingStock.map { DrugTraceHelper.formatQuantity($0) } ?? ""
        editThresholdValue = drug.lowStockThreshold.map { DrugTraceHelper.formatQuantity($0) } ?? "5"
        editPackSizeValue = drug.packSize.map { DrugTraceHelper.formatQuantity($0) } ?? ""
        editUnitValue = drug.stockUnit ?? DrugTraceHelper.defaultUnit(for: drug)
        editingStockDrug = drug
    }

    private func stockEditorSheet(for drug: LocalDrug) -> some View {
        NavigationStack {
            Form {
                Section("当前库存 — \(drug.displayName)") {
                    HStack {
                        Text("当前剩余量")
                        Spacer()
                        TextField("例如 28", text: $editStockValue)
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                    }
                    HStack {
                        Text("低库存预警阈值")
                        Spacer()
                        TextField("默认 5", text: $editThresholdValue)
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                    }
                    HStack {
                        Text("每盒/每瓶装量")
                        Spacer()
                        TextField("如 14 或 30", text: $editPackSizeValue)
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                    }
                    HStack {
                        Text("库存单位")
                        Spacer()
                        TextField("片 / 粒 / 袋", text: $editUnitValue)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
            .navigationTitle("调整库存")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { editingStockDrug = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        drug.remainingStock = Double(editStockValue.trimmingCharacters(in: .whitespacesAndNewlines))
                        drug.lowStockThreshold = Double(editThresholdValue.trimmingCharacters(in: .whitespacesAndNewlines))
                        drug.packSize = Double(editPackSizeValue.trimmingCharacters(in: .whitespacesAndNewlines))
                        drug.stockUnit = editUnitValue.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                        drug.updatedAt = .now
                        try? context.save()
                        editingStockDrug = nil
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
