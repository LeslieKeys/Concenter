import SwiftData
import SwiftUI
#if os(iOS)
import AVFoundation
import UIKit
#endif

// MARK: - Camera Product Barcode Scanner (EAN-13 / 69码 / EAN-8 / UPC / Code128)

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

    final class ScannerViewController: UIViewController {
        private nonisolated final class MetadataRelay: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
            let onStringScanned: @Sendable (String) -> Void
            init(onStringScanned: @escaping @Sendable (String) -> Void) {
                self.onStringScanned = onStringScanned
            }
            func metadataOutput(
                _ output: AVCaptureMetadataOutput,
                didOutput metadataObjects: [AVMetadataObject],
                from connection: AVCaptureConnection
            ) {
                guard let readable = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                      let value = readable.stringValue, !value.isEmpty else { return }
                onStringScanned(value)
            }
        }

        var onCodeScanned: ((String) -> Void)?
        var onCameraError: ((String) -> Void)?

        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.leslie.concenter.barcode.scanner")
        private var metadataRelay: MetadataRelay?
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var isConfigured = false
        private var shouldScan = true
        private var lastScannedCode: String?
        private var lastScannedAt: Date = .distantPast

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            metadataRelay = MetadataRelay { [weak self] code in
                Task { @MainActor [weak self] in
                    self?.handleDetectedCode(code)
                }
            }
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
                            self?.onCameraError?("未开启相机权限，请在系统设置中允许 Concenter 使用相机，或直接手动输入商品条码。")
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
            let relay = self.metadataRelay
            sessionQueue.async { [weak self] in
                guard let self, !self.isConfigured else { return }
                self.session.beginConfiguration()
                self.session.sessionPreset = .high

                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        self.onCameraError?("当前设备无可用后置摄像头，请手动输入商品条码。")
                    }
                    return
                }
                self.session.addInput(input)

                let metadataOutput = AVCaptureMetadataOutput()
                guard self.session.canAddOutput(metadataOutput) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        self.onCameraError?("无法初始化条码识别引擎，请手动输入商品条码。")
                    }
                    return
                }
                self.session.addOutput(metadataOutput)
                metadataOutput.setMetadataObjectsDelegate(relay, queue: DispatchQueue.main)

                let desiredTypes: [AVMetadataObject.ObjectType] = [
                    .ean13, .ean8, .upce, .code128, .code39, .qr, .dataMatrix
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

        private func handleDetectedCode(_ value: String) {
            guard shouldScan, !value.isEmpty else { return }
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

// MARK: - Product Barcode & Loose-Pill Manual Stock-In Sheet

struct DrugTraceScanSheet: View {
    enum EntryMode: String, CaseIterable, Identifiable {
        case scan = "扫商品条码"
        case looseManual = "散片 / 手动入库"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \LocalDrug.name) private var allDrugs: [LocalDrug]

    var preselectedDrug: LocalDrug? = nil
    var initialMode: EntryMode = .scan

    @State private var entryMode: EntryMode = .scan
    @State private var manualBarcode = ""
    @State private var scannedBarcode = ""
    @State private var isScanning = true
    @State private var isTorchOn = false
    @State private var cameraError: String?
    @State private var matchStatus: String?
    @State private var matchHint: String?

    // Stock-in form fields
    @State private var createNewDrug = false
    @State private var selectedDrugID: Int?
    @State private var drugSearchText = ""
    @State private var isChoosingDrug = false
    @State private var newDrugName = ""
    @State private var newDrugSpec = ""
    @State private var newDrugForm = ""
    @State private var quantityText = "1"
    @State private var unitText = "片"
    @State private var batchNoText = ""
    @State private var trackExpiry = true
    @State private var produceDatePicker: Date = Calendar.current.startOfDay(for: .now)
    @State private var expireDatePicker: Date = Calendar.current.date(byAdding: .month, value: 24, to: Calendar.current.startOfDay(for: .now)) ?? .now
    @State private var shelfLifeValueText = "24"
    @State private var shelfLifeUnit: ShelfLifeUnit = .months
    @State private var produceDateText = ""
    @State private var expireDateText = ""
    @State private var factoryNameText = ""
    @State private var approvalNoText = ""
    @State private var pkgSpecText = ""
    @State private var looseRemarkText = ""

    @State private var successBanner: String?
    @State private var saveError: String?

    private var activeDrugs: [LocalDrug] {
        allDrugs.filter { $0.deletedAt == nil }
    }

    private var selectedDrug: LocalDrug? {
        guard let selectedDrugID else { return nil }
        return activeDrugs.first { $0.id == selectedDrugID }
    }

    private var searchedDrugs: [LocalDrug] {
        let q = drugSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Array(activeDrugs.prefix(8)) }
        return activeDrugs.filter { drug in
            drug.name.localizedCaseInsensitiveContains(q) ||
            (drug.tradeName?.localizedCaseInsensitiveContains(q) ?? false) ||
            (drug.specification?.localizedCaseInsensitiveContains(q) ?? false) ||
            (drug.drugCode?.localizedCaseInsensitiveContains(q) ?? false) ||
            (drug.approvalNumber?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("入库方式", selection: $entryMode) {
                        ForEach(EntryMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: entryMode) { _, newMode in
                        saveError = nil
                        successBanner = nil
                        if newMode == .looseManual {
                            isScanning = false
                            if expireDateText.isEmpty {
                                recalculateExpiryFromShelfLife()
                            }
                        } else if scannedBarcode.isEmpty {
                            isScanning = true
                        }
                    }

                    if let successBanner {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text(successBanner)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Button(entryMode == .scan ? "继续扫下一盒" : "继续添加") {
                                resetForNextEntry()
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(14)
                        .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.green.opacity(0.35), lineWidth: 1))
                    }

                    if entryMode == .scan {
                        scannerCard
                        manualBarcodeCard
                        if !scannedBarcode.isEmpty {
                            stockInFormCard
                        }
                    } else {
                        stockInFormCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .concenterDismissableKeyboard()
            .navigationTitle(entryMode == .scan ? "扫码入库" : "散片 / 手动入库")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                entryMode = initialMode
                recalculateExpiryFromShelfLife()
                if initialMode == .looseManual {
                    isScanning = false
                }
                if let preselectedDrug, selectedDrugID == nil {
                    selectedDrugID = preselectedDrug.id
                    if initialMode == .scan, let pack = preselectedDrug.packSize, pack > 0 {
                        quantityText = DrugBarcodeHelper.formatQuantity(pack)
                    }
                    unitText = DrugBarcodeHelper.defaultUnit(for: preselectedDrug)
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
                        handleScannedBarcode(code)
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
                                Label(isScanning ? "对准商品条码（69码）或20位追溯码" : "已识别条码", systemImage: "barcode.viewfinder")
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
                                    resetForNextEntry()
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
            Text("macOS 端请直接在下方输入或粘贴商品条码（69码）")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .padding(14)
        .concenterGlassCard(tint: .teal)
        #endif
    }

    private var manualBarcodeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("手动输入商品条码")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("本地自动匹配")
                    .concenterTag(color: .teal)
            }
            HStack(spacing: 10) {
                TextField("输入商品条码（69码）或20位追溯码", text: $manualBarcode)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .autocorrectionDisabled()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .onSubmit {
                        handleScannedBarcode(manualBarcode)
                    }
                Button("匹配") {
                    handleScannedBarcode(manualBarcode)
                }
                .buttonStyle(.borderedProminent)
                .disabled(manualBarcode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(14)
        .concenterGlassCard(tint: .teal)
    }

    private var stockInFormCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if entryMode == .scan {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(DrugBarcodeHelper.isChina20DigitTraceCode(scannedBarcode) ? "药品追溯码（自动取前7位匹配）" : "商品条码")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(scannedBarcode)
                            .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                            .textSelection(.enabled)
                    }
                    Spacer()
                    switch DrugBarcodeHelper.classify(scannedBarcode) {
                    case .productBarcode:
                        Text("商品条码")
                            .concenterTag(color: .teal)
                    case .traceCode20(let prefix7):
                        Text("追溯码前7位 \(prefix7)")
                            .concenterTag(color: .indigo)
                    case .tracePrefix7:
                        Text("追溯码前7位")
                            .concenterTag(color: .indigo)
                    case .other:
                        EmptyView()
                    }
                }
                if let matchStatus {
                    Label(matchStatus, systemImage: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                if let matchHint {
                    Label(matchHint, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "pills.fill")
                        .font(.title3)
                        .foregroundStyle(.indigo)
                        .frame(width: 34, height: 34)
                        .background(Color.indigo.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("散片 / 手动入库")
                            .font(.subheadline.weight(.semibold))
                        Text("无药盒或拆板散片可直接填写数量、生产日期与保质期，自动开启临期提醒。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
            }

            // Drug selection or creation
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
                    if let drug = selectedDrug, !isChoosingDrug {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: DosageFormIcon.symbol(drug.dosageForm))
                                    .foregroundStyle(.teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(drug.displayName)
                                        .font(.subheadline.weight(.semibold))
                                    if let spec = drug.specification, !spec.isEmpty {
                                        Text(spec)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button("更换") {
                                    isChoosingDrug = true
                                    drugSearchText = ""
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            HStack(spacing: 8) {
                                Text("当前库存：\(DrugBarcodeHelper.formatQuantity(drug.remainingStock ?? 0)) \(DrugBarcodeHelper.defaultUnit(for: drug))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let qty = Double(quantityText), qty > 0 {
                                    Text("→ 入库后：\(DrugBarcodeHelper.formatQuantity((drug.remainingStock ?? 0) + qty)) \(unitText)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .foregroundStyle(.secondary)
                                TextField("手动搜索药品名 / 商品名 / 规格 / 条码", text: $drugSearchText)
                                    .autocorrectionDisabled()
                                if !drugSearchText.isEmpty {
                                    Button {
                                        drugSearchText = ""
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                            if searchedDrugs.isEmpty {
                                Text(activeDrugs.isEmpty ? "药品库为空，请开启上方「作为新药品加入药品库」。" : "未搜索到「\(drugSearchText)」，可换个关键词或新建药品。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 4)
                            } else {
                                VStack(spacing: 6) {
                                    ForEach(searchedDrugs) { drug in
                                        Button {
                                            selectedDrugID = drug.id
                                            isChoosingDrug = false
                                            drugSearchText = ""
                                            applyDefaults(from: drug)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: DosageFormIcon.symbol(drug.dosageForm))
                                                    .font(.caption)
                                                    .foregroundStyle(.teal)
                                                    .frame(width: 24, height: 24)
                                                    .background(Color.teal.opacity(0.12), in: Circle())
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(drug.displayName)
                                                        .font(.subheadline.weight(.medium))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                    if let spec = drug.specification, !spec.isEmpty {
                                                        Text(spec)
                                                            .font(.caption2)
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                    }
                                                }
                                                Spacer()
                                                if selectedDrugID == drug.id {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .foregroundStyle(.teal)
                                                } else if let stock = drug.remainingStock {
                                                    Text("\(DrugBarcodeHelper.formatQuantity(stock))\(DrugBarcodeHelper.defaultUnit(for: drug))")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 7)
                                            .background(
                                                (selectedDrugID == drug.id ? Color.teal.opacity(0.12) : Color.primary.opacity(0.03)),
                                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                if drugSearchText.isEmpty && activeDrugs.count > 8 {
                                    Text("共 \(activeDrugs.count) 种药品，输入关键词可快速检索全部药品")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            // Quantity & Unit
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entryMode == .scan ? "本次入库数量（每盒装量）" : "散片 / 手动入库数量")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            TextField(entryMode == .scan ? "如 14 或 30" : "如 6 或 0.5", text: $quantityText)
                                #if os(iOS)
                                .keyboardType(.decimalPad)
                                #endif
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            Button {
                                adjustEnteredQuantity(by: -1)
                            } label: {
                                Image(systemName: "minus")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 32, height: 34)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            Button {
                                adjustEnteredQuantity(by: 1)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 32, height: 34)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("单位")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        TextField("片/粒/袋", text: $unitText)
                            .frame(width: 76)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                if entryMode == .scan, let pack = selectedDrug?.packSize, pack > 0 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach([1, 2, 3], id: \.self) { boxes in
                                let target = DrugBarcodeHelper.formatQuantity(pack * Double(boxes))
                                let active = (quantityText.trimmingCharacters(in: .whitespacesAndNewlines) == target)
                                Button("\(boxes)盒（\(target)\(unitText)）") {
                                    quantityText = target
                                }
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(active ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
                                .foregroundStyle(active ? .white : .primary)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            // Production date & Shelf life (auto-calculates expiry date & schedules alerts)
            VStack(alignment: .leading, spacing: 10) {
                Toggle("记录生产日期与保质期（临期提醒）", isOn: $trackExpiry)
                    .font(.subheadline.weight(.medium))
                    .onChange(of: trackExpiry) { _, enabled in
                        if enabled && expireDateText.isEmpty {
                            recalculateExpiryFromShelfLife()
                        }
                    }

                if trackExpiry {
                    DatePicker("生产日期", selection: $produceDatePicker, displayedComponents: .date)
                        .font(.subheadline)
                        .onChange(of: produceDatePicker) { _, _ in
                            recalculateExpiryFromShelfLife()
                        }

                    HStack(spacing: 10) {
                        Text("保质期")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        TextField("如 24", text: $shelfLifeValueText)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .frame(width: 68)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .onChange(of: shelfLifeValueText) { _, _ in
                                recalculateExpiryFromShelfLife()
                            }
                        Picker("单位", selection: $shelfLifeUnit) {
                            ForEach(ShelfLifeUnit.allCases) { unit in
                                Text(unit.rawValue).tag(unit)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: shelfLifeUnit) { _, _ in
                            recalculateExpiryFromShelfLife()
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach([12, 18, 24, 36], id: \.self) { months in
                                let active = (shelfLifeUnit == .months && shelfLifeValueText == "\(months)")
                                Button("\(months)个月") {
                                    shelfLifeUnit = .months
                                    shelfLifeValueText = "\(months)"
                                    recalculateExpiryFromShelfLife()
                                }
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(active ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
                                .foregroundStyle(active ? .white : .primary)
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    DatePicker("有效期至", selection: $expireDatePicker, displayedComponents: .date)
                        .font(.subheadline)
                        .onChange(of: expireDatePicker) { _, newDate in
                            expireDateText = DrugBarcodeHelper.formatISODate(newDate)
                        }

                    if let daysLeft = DrugBarcodeHelper.daysUntilExpiry(expireDate: expireDateText) {
                        HStack(spacing: 6) {
                            Image(systemName: daysLeft < 0 ? "exclamationmark.octagon.fill" : (daysLeft <= 30 ? "clock.badge.exclamationmark" : "bell.badge.fill"))
                                .font(.caption)
                            if daysLeft < 0 {
                                Text("该批次已过期 \(abs(daysLeft)) 天，请勿服用")
                            } else if daysLeft == 0 {
                                Text("该批次今日到期")
                            } else if daysLeft <= 30 {
                                Text("已进入临期（剩余 \(daysLeft) 天），将立即提醒并推送到期通知")
                            } else {
                                Text("剩余 \(daysLeft) 天，将在到期前 30 天、7 天及当天 09:00 推送临期提醒")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(daysLeft < 0 ? .red : (daysLeft <= 30 ? .orange : .teal))
                    }
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if entryMode == .looseManual {
                TextField("散片备注 / 批号（选填，如 拆盒散片）", text: $looseRemarkText)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            DisclosureGroup("更多批次与厂商信息（选填）") {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        TextField("批号（如 250301）", text: $batchNoText)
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
                Label(entryMode == .scan ? "确认扫码入库" : "确认散片入库", systemImage: "plus.circle.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
            .disabled((!createNewDrug && selectedDrugID == nil) || (createNewDrug && newDrugName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
        .padding(16)
        .concenterGlassCard(tint: .teal)
    }

    private func adjustEnteredQuantity(by delta: Double) {
        let current = Double(quantityText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")) ?? 0
        let next = max(0.5, ((current + delta) * 100).rounded() / 100)
        quantityText = DrugBarcodeHelper.formatQuantity(next)
    }

    private func recalculateExpiryFromShelfLife() {
        produceDateText = DrugBarcodeHelper.formatISODate(produceDatePicker)
        if let val = Int(shelfLifeValueText.trimmingCharacters(in: .whitespacesAndNewlines)),
           val > 0,
           let computed = DrugBarcodeHelper.calculateExpiryDate(from: produceDatePicker, value: val, unit: shelfLifeUnit) {
            expireDatePicker = computed
            expireDateText = DrugBarcodeHelper.formatISODate(computed)
        } else if expireDateText.isEmpty {
            expireDateText = DrugBarcodeHelper.formatISODate(expireDatePicker)
        }
    }

    private func resetForNextEntry() {
        scannedBarcode = ""
        manualBarcode = ""
        matchStatus = nil
        matchHint = nil
        saveError = nil
        successBanner = nil
        batchNoText = ""
        looseRemarkText = ""
        factoryNameText = ""
        approvalNoText = ""
        pkgSpecText = ""
        recalculateExpiryFromShelfLife()
        isScanning = (entryMode == .scan)
    }

    private func applyDefaults(from drug: LocalDrug) {
        if entryMode == .scan {
            if let pack = drug.packSize, pack > 0 {
                quantityText = DrugBarcodeHelper.formatQuantity(pack)
            } else if let parsed = DrugBarcodeHelper.parsePackSpec(nil, specification: drug.specification, dosageForm: drug.dosageForm).quantity {
                quantityText = DrugBarcodeHelper.formatQuantity(parsed)
            }
        }
        unitText = DrugBarcodeHelper.defaultUnit(for: drug)
        if approvalNoText.isEmpty, let approval = drug.approvalNumber { approvalNoText = approval }
        if factoryNameText.isEmpty, let company = drug.companyCN { factoryNameText = company }
    }

    private func handleScannedBarcode(_ raw: String) {
        let code = DrugBarcodeHelper.normalizeBarcode(raw)
        guard !code.isEmpty else {
            matchHint = "未能识别有效条码，请重新扫描或手动输入。"
            return
        }
        scannedBarcode = code
        manualBarcode = code
        isScanning = false
        successBanner = nil
        saveError = nil
        matchStatus = nil
        matchHint = nil

        if let matched = DrugBarcodeHelper.matchLocalDrug(barcode: code, in: activeDrugs) {
            createNewDrug = false
            selectedDrugID = matched.id
            isChoosingDrug = false
            applyDefaults(from: matched)
            if case .traceCode20(let prefix7) = DrugBarcodeHelper.classify(code) {
                matchStatus = "未检测到商品码，已按追溯码前7位（\(prefix7)）自动匹配：\(matched.displayName)"
            } else {
                matchStatus = "已自动匹配药品：\(matched.displayName)"
            }
        } else if let preselectedDrug {
            createNewDrug = false
            selectedDrugID = preselectedDrug.id
            isChoosingDrug = false
            applyDefaults(from: preselectedDrug)
            if case .traceCode20(let prefix7) = DrugBarcodeHelper.classify(code) {
                matchHint = "已提取追溯码前7位（\(prefix7)），入库后将自动绑定到「\(preselectedDrug.name)」。"
            } else {
                matchHint = "该商品条码尚未绑定，确认入库后将自动绑定到「\(preselectedDrug.name)」，下次扫码即自动识别。"
            }
        } else {
            if activeDrugs.isEmpty {
                createNewDrug = true
            } else {
                isChoosingDrug = true
            }
            if case .traceCode20(let prefix7) = DrugBarcodeHelper.classify(code) {
                matchHint = "已识别20位追溯码（前7位：\(prefix7)），暂未匹配到本地药品，请在下方搜索选择或新建药品以绑定。"
            } else {
                matchHint = "本地药品库暂未绑定该商品条码，请在下方搜索选择或新建药品，入库后将自动记住此条码。"
            }
        }
    }

    private func confirmStockIn() {
        let cleanedQty = quantityText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let addedQty = Double(cleanedQty), addedQty.isFinite, addedQty > 0 else {
            saveError = "请输入大于 0 的有效入库数量。"
            return
        }
        let unit = unitText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "份" : unitText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isLooseManual = (entryMode == .looseManual)
        let barcode = isLooseManual ? nil : scannedBarcode.nilIfEmpty
        let canonicalCode = barcode.map { DrugBarcodeHelper.canonicalDrugCode($0) }
        let recordKey = DrugBarcodeHelper.generateStockInRecordKey(barcode: canonicalCode)

        let effectiveProduceDate: String? = trackExpiry
            ? (produceDateText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? DrugBarcodeHelper.formatISODate(produceDatePicker))
            : nil
        let effectiveExpireDate: String? = trackExpiry
            ? (LocalSchedule.localDate(expireDateText).map { DrugBarcodeHelper.formatISODate($0) } ?? DrugBarcodeHelper.formatISODate(expireDatePicker))
            : nil
        let effectiveBatchNo: String? = batchNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? looseRemarkText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let effectivePkgSpec: String = pkgSpecText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (isLooseManual ? "散片手动入库" : "")
            : pkgSpecText.trimmingCharacters(in: .whitespacesAndNewlines)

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
                approvalNumber: approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                companyCN: factoryNameText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                dosageForm: newDrugForm.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                specification: newDrugSpec.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                drugCode: canonicalCode,
                remainingStock: addedQty,
                lowStockThreshold: max(5, (addedQty * 0.2).rounded()),
                packSize: isLooseManual ? nil : addedQty,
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
            if !isLooseManual && (drug.packSize == nil || (drug.packSize ?? 0) <= 0) {
                drug.packSize = addedQty
            }
            if (drug.stockUnit ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                drug.stockUnit = unit
            }
            if let canonicalCode, (drug.drugCode ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                drug.drugCode = canonicalCode
            }
            if (drug.approvalNumber ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let approval = approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty {
                drug.approvalNumber = approval
            }
            drug.updatedAt = .now
            targetDrug = drug
        }

        let record = LocalTraceRecord(
            traceCode: recordKey,
            productCode: canonicalCode,
            drugID: targetDrug.id,
            drugName: targetDrug.displayName,
            specification: targetDrug.specification ?? newDrugSpec,
            pkgSpec: effectivePkgSpec,
            addedQuantity: addedQty,
            unit: unit,
            batchNo: effectiveBatchNo,
            produceDate: effectiveProduceDate,
            expireDate: effectiveExpireDate,
            factoryName: factoryNameText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            approvalNumber: approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            source: isLooseManual ? "manual_loose" : "barcode",
            scannedAt: .now,
            updatedAt: .now
        )
        context.insert(record)

        do {
            try context.save()
            Task { try? await ReminderService.refresh(context: context) }
            #if os(iOS)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            #endif
            let totalStr = DrugBarcodeHelper.formatQuantity(targetDrug.remainingStock ?? addedQty)
            let expiryNote = effectiveExpireDate.map { "（效期 \($0)）" } ?? ""
            successBanner = "已入库「\(targetDrug.name)」+\(DrugBarcodeHelper.formatQuantity(addedQty))\(unit)\(expiryNote)，当前余量 \(totalStr)\(unit)"
            scannedBarcode = ""
            manualBarcode = ""
            looseRemarkText = ""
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

// MARK: - Detailed Stock & Expiry Management View

struct StockManagementView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \LocalDrug.name) private var allDrugs: [LocalDrug]
    @Query(sort: \LocalSchedule.reminderTime) private var allSchedules: [LocalSchedule]
    @Query(sort: \LocalTraceRecord.scannedAt, order: .reverse) private var allRecords: [LocalTraceRecord]

    enum Segment: String, CaseIterable, Identifiable {
        case overview = "库存概览"
        case alerts = "预警与临期"
        case records = "入库记录"
        var id: String { rawValue }
    }

    var initialSegment: Segment = .overview

    @State private var segment: Segment = .overview
    @State private var searchText = ""
    @State private var showScanner = false
    @State private var scannerInitialMode: DrugTraceScanSheet.EntryMode = .scan
    @State private var scannerDrug: LocalDrug?
    @State private var editingStockDrug: LocalDrug?
    @State private var editingRecord: LocalTraceRecord?
    @State private var deletingRecord: LocalTraceRecord?
    @State private var editStockValue = ""
    @State private var editThresholdValue = ""
    @State private var editPackSizeValue = ""
    @State private var editUnitValue = ""

    private var activeDrugs: [LocalDrug] {
        allDrugs.filter { $0.deletedAt == nil }
    }

    private var activeRecords: [LocalTraceRecord] {
        allRecords.filter { $0.deletedAt == nil }
    }

    private var lowStockDrugs: [LocalDrug] {
        activeDrugs.filter(\.isLowStock)
    }

    private var expiringRecords: [LocalTraceRecord] {
        activeRecords.filter { $0.isExpired || $0.isExpiringSoon }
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

    private var filteredRecords: [LocalTraceRecord] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return activeRecords }
        return activeRecords.filter {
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
                case .records:
                    recordsSection
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .navigationTitle("库存与效期")
        .searchable(text: $searchText, prompt: "搜索药品名、商品条码或批号")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    scannerDrug = nil
                    scannerInitialMode = .looseManual
                    showScanner = true
                } label: {
                    Label("散片入库", systemImage: "pills.fill")
                }
                .help("散片 / 手动添加库存与效期")
                Button {
                    scannerDrug = nil
                    scannerInitialMode = .scan
                    showScanner = true
                } label: {
                    Label("扫商品码", systemImage: "barcode.viewfinder")
                }
            }
        }
        .onAppear {
            segment = initialSegment
        }
        .sheet(isPresented: $showScanner) {
            DrugTraceScanSheet(preselectedDrug: scannerDrug, initialMode: scannerInitialMode)
        }
        .sheet(item: $editingStockDrug) { drug in
            stockEditorSheet(for: drug)
        }
        .sheet(item: $editingRecord) { record in
            StockRecordEditorSheet(record: record)
        }
        .confirmationDialog(
            "删除这条入库批次记录？",
            isPresented: Binding(get: { deletingRecord != nil }, set: { if !$0 { deletingRecord = nil } }),
            titleVisibility: .visible
        ) {
            if let record = deletingRecord {
                Button("删除并回退库存（-\(DrugBarcodeHelper.formatQuantity(record.addedQuantity))\(record.unit)）", role: .destructive) {
                    deleteStockRecord(record, adjustStock: true)
                    deletingRecord = nil
                }
                Button("仅删除记录（保持当前库存）") {
                    deleteStockRecord(record, adjustStock: false)
                    deletingRecord = nil
                }
            }
            Button("取消", role: .cancel) { deletingRecord = nil }
        } message: {
            if let record = deletingRecord {
                Text("批次：\(record.drugName)（+\(DrugBarcodeHelper.formatQuantity(record.addedQuantity))\(record.unit)）。可选择同时扣减库存，或仅清理批次记录。")
            }
        }
    }

    private var summaryStrip: some View {
        HStack(spacing: 10) {
            metricTile(title: "在管药品", value: "\(activeDrugs.filter { $0.remainingStock != nil }.count)", tint: .teal)
            metricTile(title: "低库存", value: "\(lowStockDrugs.count)", tint: lowStockDrugs.isEmpty ? .green : .orange)
            metricTile(title: "临期/过期", value: "\(expiringRecords.count)", tint: expiringRecords.isEmpty ? .green : .red)
            metricTile(title: "入库批次", value: "\(activeRecords.count)", tint: .indigo)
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
            ContentUnavailableView("暂无药品库存", systemImage: "shippingbox", description: Text("点击右上角扫码或散片按钮，快速添加药品库存与有效期。"))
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
        let unit = DrugBarcodeHelper.defaultUnit(for: drug)
        let daysLeft = DrugBarcodeHelper.estimatedDaysRemaining(for: drug, schedules: allSchedules)
        let latestRecord = activeRecords.first(where: { $0.drugID == drug.id })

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
                                .concenterTag(color: .orange)
                        }
                    }
                    HStack(spacing: 8) {
                        if let spec = drug.specification, !spec.isEmpty {
                            Text(spec)
                        }
                        if let pack = drug.packSize, pack > 0 {
                            Text("每盒 \(DrugBarcodeHelper.formatQuantity(pack))\(unit)")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    if let stock = drug.remainingStock {
                        Text("\(DrugBarcodeHelper.formatQuantity(stock)) \(unit)")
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

            if let record = latestRecord, let exp = record.expireDate, !exp.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: record.isExpired ? "exclamationmark.octagon.fill" : (record.isExpiringSoon ? "clock.badge.exclamationmark" : "checkmark.shield"))
                        .font(.caption2)
                    Text("最近入库 · 有效期至 \(exp)")
                        .font(.caption2)
                }
                .foregroundStyle(record.isExpired ? .red : (record.isExpiringSoon ? .orange : .secondary))
            }

            HStack(spacing: 8) {
                Button {
                    scannerDrug = drug
                    scannerInitialMode = .scan
                    showScanner = true
                } label: {
                    Label("扫码", systemImage: "barcode.viewfinder")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    scannerDrug = drug
                    scannerInitialMode = .looseManual
                    showScanner = true
                } label: {
                    Label("散片+", systemImage: "pills.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if let pack = drug.packSize, pack > 0 {
                    Button {
                        quickAdjustStock(drug, delta: pack)
                    } label: {
                        Text("+1盒(\(DrugBarcodeHelper.formatQuantity(pack)))")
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
        if lowStockDrugs.isEmpty && expiringRecords.isEmpty {
            ContentUnavailableView("库存状态良好", systemImage: "checkmark.seal.fill", description: Text("当前没有低库存药品，也没有 30 天内临期或已过期的批次。"))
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
                if !expiringRecords.isEmpty {
                    Text("临期 / 已过期批次（\(expiringRecords.count)）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                    ForEach(expiringRecords, id: \.traceCode) { record in
                        stockRecordRow(record)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var recordsSection: some View {
        if filteredRecords.isEmpty {
            ContentUnavailableView("暂无入库记录", systemImage: "barcode.viewfinder", description: Text("扫描药盒商品条码或手动添加散片后，将自动记录生产日期、有效期与入库时间。"))
                .padding(.top, 24)
        } else {
            LazyVStack(spacing: 10) {
                ForEach(filteredRecords, id: \.traceCode) { record in
                    stockRecordRow(record)
                }
            }
        }
    }

    private func stockRecordRow(_ record: LocalTraceRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(record.drugName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("+\(DrugBarcodeHelper.formatQuantity(record.addedQuantity)) \(record.unit)")
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(.green)
            }
            HStack(spacing: 8) {
                Text(DrugBarcodeHelper.displayBarcode(from: record.traceCode, productCode: record.productCode))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Spacer()
                let isLoose = (record.source == "manual_loose")
                Text(isLoose ? "散片手动" : "商品扫码")
                    .concenterTag(color: isLoose ? .indigo : .teal)
            }
            HStack(spacing: 10) {
                if let prod = record.produceDate, !prod.isEmpty {
                    Text("生产：\(prod)")
                }
                if let batch = record.batchNo, !batch.isEmpty {
                    Text("批号/备注：\(batch)")
                }
                if let exp = record.expireDate, !exp.isEmpty {
                    let days = DrugBarcodeHelper.daysUntilExpiry(expireDate: exp)
                    let expLabel: String = {
                        guard let days else { return "效期：\(exp)" }
                        if days < 0 { return "已过期 \(abs(days)) 天（\(exp)）" }
                        if days == 0 { return "今日到期（\(exp)）" }
                        if days <= 30 { return "临期剩 \(days) 天（\(exp)）" }
                        return "效期：\(exp)"
                    }()
                    Text(expLabel)
                        .foregroundStyle(record.isExpired ? .red : (record.isExpiringSoon ? .orange : .secondary))
                }
                Spacer()
                Text(record.scannedAt.formatted(date: .abbreviated, time: .shortened))
                Image(systemName: "pencil.circle")
                    .foregroundStyle(.teal)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .concenterGlassCard(tint: record.isExpired ? .red : (record.isExpiringSoon ? .orange : .teal))
        .contentShape(Rectangle())
        .onTapGesture {
            editingRecord = record
        }
        .contextMenu {
            Button {
                editingRecord = record
            } label: {
                Label("编辑批次与效期", systemImage: "pencil")
            }
            Button(role: .destructive) {
                deletingRecord = record
            } label: {
                Label("删除记录并回退库存", systemImage: "trash")
            }
        }
    }

    private func deleteStockRecord(_ record: LocalTraceRecord, adjustStock: Bool) {
        if adjustStock,
           let drugID = record.drugID,
           let drug = activeDrugs.first(where: { $0.id == drugID }),
           let current = drug.remainingStock, current.isFinite {
            drug.remainingStock = max(0, ((current - record.addedQuantity) * 100).rounded() / 100)
            drug.updatedAt = .now
        }
        record.deletedAt = .now
        record.updatedAt = .now
        try? context.save()
        Task { try? await ReminderService.refresh(context: context) }
    }

    private func quickAdjustStock(_ drug: LocalDrug, delta: Double) {
        let current = (drug.remainingStock?.isFinite == true) ? (drug.remainingStock ?? 0) : 0
        drug.remainingStock = max(0, ((current + delta) * 100).rounded() / 100)
        drug.updatedAt = .now
        try? context.save()
    }

    private func beginEditingStock(_ drug: LocalDrug) {
        editStockValue = drug.remainingStock.map { DrugBarcodeHelper.formatQuantity($0) } ?? ""
        editThresholdValue = drug.lowStockThreshold.map { DrugBarcodeHelper.formatQuantity($0) } ?? "5"
        editPackSizeValue = drug.packSize.map { DrugBarcodeHelper.formatQuantity($0) } ?? ""
        editUnitValue = drug.stockUnit ?? DrugBarcodeHelper.defaultUnit(for: drug)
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
            .concenterDismissableKeyboard()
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
                        let parseNonNeg: (String) -> Double? = { s in
                            let c = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
                            guard let v = Double(c), v.isFinite else { return nil }
                            return max(0, v)
                        }
                        drug.remainingStock = parseNonNeg(editStockValue)
                        drug.lowStockThreshold = parseNonNeg(editThresholdValue)
                        if let p = parseNonNeg(editPackSizeValue), p > 0 {
                            drug.packSize = p
                        } else if editPackSizeValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            drug.packSize = nil
                        }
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

// MARK: - Lightweight Product Barcode Picker Sheet (for AddDrugView / DrugEditorView)

struct ProductBarcodePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onPicked: (String) -> Void

    @State private var manualCode = ""
    @State private var isTorchOn = false
    @State private var cameraError: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                #if os(iOS)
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
                    .frame(height: 220)
                    .padding()
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                } else {
                    BarcodeScannerView(
                        isScanning: true,
                        isTorchOn: isTorchOn,
                        onCodeScanned: { raw in
                            let canonical = DrugBarcodeHelper.canonicalDrugCode(raw)
                            guard !canonical.isEmpty else { return }
                            onPicked(canonical)
                            dismiss()
                        },
                        onCameraError: { err in
                            cameraError = err
                        }
                    )
                    .frame(height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay(
                        ZStack {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.85), lineWidth: 2)
                                .frame(width: 240, height: 110)
                            VStack {
                                HStack {
                                    Label("对准商品条码（69码）或20位追溯码", systemImage: "barcode.viewfinder")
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
                            }
                            .padding(12)
                        }
                    )
                }
                #else
                VStack(spacing: 8) {
                    Image(systemName: "barcode.viewfinder")
                        .font(.largeTitle)
                        .foregroundStyle(.teal)
                    Text("macOS 端请在下方输入或粘贴商品条码（69码）")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
                .padding(14)
                .concenterGlassCard(tint: .teal)
                #endif

                HStack(spacing: 10) {
                    TextField("手动输入商品条码或20位追溯码", text: $manualCode)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                        .autocorrectionDisabled()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Button("确定") {
                        let canonical = DrugBarcodeHelper.canonicalDrugCode(manualCode)
                        guard !canonical.isEmpty else { return }
                        onPicked(canonical)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(manualCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Spacer()
            }
            .padding(16)
            .concenterDismissableKeyboard()
            .navigationTitle("扫描商品条码")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Edit Existing Stock-In Batch Record Sheet (Barcode / Production Date / Shelf Life / Quantity)

struct StockRecordEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var allDrugs: [LocalDrug]

    let record: LocalTraceRecord
    var onSaved: (() -> Void)? = nil

    @State private var quantityText = ""
    @State private var unitText = ""
    @State private var syncStockDelta = true

    @State private var codeText = ""
    @State private var syncCodeToDrug = true
    @State private var showingScanner = false

    @State private var trackExpiry = true
    @State private var produceDatePicker: Date = Calendar.current.startOfDay(for: .now)
    @State private var expireDatePicker: Date = Calendar.current.date(byAdding: .month, value: 24, to: Calendar.current.startOfDay(for: .now)) ?? .now
    @State private var shelfLifeValueText = ""
    @State private var shelfLifeUnit: ShelfLifeUnit = .months
    @State private var produceDateText = ""
    @State private var expireDateText = ""

    @State private var batchNoText = ""
    @State private var pkgSpecText = ""
    @State private var factoryNameText = ""
    @State private var approvalNoText = ""
    @State private var showingDeleteConfirm = false
    @State private var error: String?

    private var linkedDrug: LocalDrug? {
        guard let id = record.drugID else { return nil }
        return allDrugs.first(where: { $0.id == id && $0.deletedAt == nil })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("药品与入库数量") {
                    LabeledContent("药品", value: record.drugName)
                    HStack {
                        Text("本次入库数量")
                        Spacer()
                        TextField("数量", text: $quantityText)
                            .multilineTextAlignment(.trailing)
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                    }
                    HStack {
                        Text("单位")
                        Spacer()
                        TextField("片 / 粒 / 袋", text: $unitText)
                            .multilineTextAlignment(.trailing)
                    }
                    if linkedDrug != nil {
                        Toggle("同步调整药品当前库存差额", isOn: $syncStockDelta)
                    }
                }

                Section {
                    HStack {
                        TextField("商品条码（69码）或追溯码前7位", text: $codeText)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Button {
                            showingScanner = true
                        } label: {
                            Label("扫码", systemImage: "barcode.viewfinder")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let prefix7 = DrugBarcodeHelper.tracePrefix7(codeText) {
                        Label("已识别追溯码前 7 位（\(prefix7)）", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.indigo)
                    }
                    if linkedDrug != nil {
                        Toggle("同步更新药品的商品码 / 追溯码前缀", isOn: $syncCodeToDrug)
                    }
                } header: {
                    Text("商品条码 / 追溯码")
                } footer: {
                    Text("支持补扫或修改商品条码（69码）；若药盒无商品码，扫描 20 位追溯码会自动提取前 7 位用于本地识别。")
                }

                Section {
                    Toggle("记录生产日期与保质期（临期提醒）", isOn: $trackExpiry)
                    if trackExpiry {
                        DatePicker("生产日期", selection: $produceDatePicker, displayedComponents: .date)
                            .onChange(of: produceDatePicker) { _, _ in
                                produceDateText = DrugBarcodeHelper.formatISODate(produceDatePicker)
                                recalculateExpiryIfShelfLifeSet()
                            }
                        HStack {
                            Text("保质期")
                            Spacer()
                            TextField("如 24", text: $shelfLifeValueText)
                                .multilineTextAlignment(.trailing)
                                #if os(iOS)
                                .keyboardType(.numberPad)
                                #endif
                                .frame(width: 64)
                                .onChange(of: shelfLifeValueText) { _, _ in
                                    recalculateExpiryIfShelfLifeSet()
                                }
                            Picker("单位", selection: $shelfLifeUnit) {
                                ForEach(ShelfLifeUnit.allCases) { unit in
                                    Text(unit.rawValue).tag(unit)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 150)
                            .onChange(of: shelfLifeUnit) { _, _ in
                                recalculateExpiryIfShelfLifeSet()
                            }
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach([12, 18, 24, 36], id: \.self) { months in
                                    let active = (shelfLifeUnit == .months && shelfLifeValueText == "\(months)")
                                    Button("\(months)个月") {
                                        shelfLifeUnit = .months
                                        shelfLifeValueText = "\(months)"
                                        recalculateExpiryIfShelfLifeSet()
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(active ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
                                    .foregroundStyle(active ? .white : .primary)
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        DatePicker("有效期至", selection: $expireDatePicker, displayedComponents: .date)
                            .onChange(of: expireDatePicker) { _, newDate in
                                expireDateText = DrugBarcodeHelper.formatISODate(newDate)
                            }
                        if let daysLeft = DrugBarcodeHelper.daysUntilExpiry(expireDate: expireDateText) {
                            HStack(spacing: 6) {
                                Image(systemName: daysLeft < 0 ? "exclamationmark.octagon.fill" : (daysLeft <= 30 ? "clock.badge.exclamationmark" : "bell.badge.fill"))
                                if daysLeft < 0 {
                                    Text("已过期 \(abs(daysLeft)) 天")
                                } else if daysLeft == 0 {
                                    Text("今日到期")
                                } else if daysLeft <= 30 {
                                    Text("临期：剩余 \(daysLeft) 天")
                                } else {
                                    Text("剩余 \(daysLeft) 天（将在到期前 30 天、7 天及当天提醒）")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(daysLeft < 0 ? .red : (daysLeft <= 30 ? .orange : .teal))
                        }
                    }
                } header: {
                    Text("生产日期与有效期")
                }

                Section("批次与厂商信息（选填）") {
                    TextField("批号 / 散片备注", text: $batchNoText)
                    TextField("包装规格（如 14片/盒）", text: $pkgSpecText)
                    TextField("生产企业", text: $factoryNameText)
                    TextField("国药准字 / 批准文号", text: $approvalNoText)
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }

                Section {
                    Button(syncStockDelta && linkedDrug != nil ? "删除此入库批次并回退库存" : "删除此入库批次记录", role: .destructive) {
                        showingDeleteConfirm = true
                    }
                }
            }
            .concenterDismissableKeyboard()
            .navigationTitle("编辑入库批次")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveChanges() }
                }
            }
            .sheet(isPresented: $showingScanner) {
                ProductBarcodePickerSheet { code in
                    codeText = code
                }
            }
            .confirmationDialog("确认删除此入库批次？", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
                Button(syncStockDelta && linkedDrug != nil ? "确认删除并回退库存" : "确认删除记录", role: .destructive) {
                    if syncStockDelta,
                       let drug = linkedDrug,
                       let current = drug.remainingStock, current.isFinite {
                        drug.remainingStock = max(0, ((current - record.addedQuantity) * 100).rounded() / 100)
                        drug.updatedAt = .now
                    }
                    record.deletedAt = .now
                    record.updatedAt = .now
                    try? context.save()
                    Task { try? await ReminderService.refresh(context: context) }
                    onSaved?()
                    dismiss()
                }
                Button("取消", role: .cancel) { }
            } message: {
                Text(syncStockDelta && linkedDrug != nil
                     ? "将删除该入库批次，并从「\(record.drugName)」当前库存扣回 \(DrugBarcodeHelper.formatQuantity(record.addedQuantity))\(record.unit)。"
                     : "将删除该入库批次记录（当前药品库存保持不变）。")
            }
            .onAppear {
                loadInitialValues()
            }
        }
    }

    private func loadInitialValues() {
        quantityText = DrugBarcodeHelper.formatQuantity(record.addedQuantity)
        unitText = record.unit
        let displayCode = DrugBarcodeHelper.displayBarcode(from: record.traceCode, productCode: record.productCode)
        codeText = displayCode.hasPrefix("LOOSE-") ? (linkedDrug?.drugCode ?? "") : displayCode
        batchNoText = record.batchNo ?? ""
        pkgSpecText = record.pkgSpec
        factoryNameText = record.factoryName ?? linkedDrug?.companyCN ?? ""
        approvalNoText = record.approvalNumber ?? linkedDrug?.approvalNumber ?? ""

        if let prod = record.produceDate, !prod.isEmpty {
            produceDateText = prod
            if let parsed = LocalSchedule.localDate(prod) {
                produceDatePicker = parsed
            }
            trackExpiry = true
        }
        if let exp = record.expireDate, !exp.isEmpty {
            expireDateText = exp
            if let parsedExp = LocalSchedule.localDate(exp) {
                expireDatePicker = parsedExp
            }
            trackExpiry = true
            // Infer shelf life in months if both produceDate and expireDate are set
            if let prod = record.produceDate,
               let start = LocalSchedule.localDate(prod),
               let end = LocalSchedule.localDate(exp) {
                let comps = Calendar.current.dateComponents([.month, .day], from: start, to: end)
                if let months = comps.month, months > 0, abs(comps.day ?? 0) <= 3 {
                    shelfLifeValueText = "\(months)"
                    shelfLifeUnit = .months
                }
            }
        } else if (record.produceDate ?? "").isEmpty {
            trackExpiry = false
        }
    }

    private func recalculateExpiryIfShelfLifeSet() {
        guard let val = Int(shelfLifeValueText.trimmingCharacters(in: .whitespacesAndNewlines)),
              val > 0,
              let computed = DrugBarcodeHelper.calculateExpiryDate(from: produceDatePicker, value: val, unit: shelfLifeUnit) else {
            return
        }
        expireDatePicker = computed
        expireDateText = DrugBarcodeHelper.formatISODate(computed)
    }

    private func saveChanges() {
        let cleanedQty = quantityText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let newQty = Double(cleanedQty), newQty.isFinite, newQty > 0 else {
            error = "请输入大于 0 的有效入库数量。"
            return
        }

        let delta = ((newQty - record.addedQuantity) * 100).rounded() / 100
        record.addedQuantity = newQty
        record.unit = unitText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? record.unit : unitText.trimmingCharacters(in: .whitespacesAndNewlines)

        let canonicalCode = DrugBarcodeHelper.canonicalDrugCode(codeText)
        if !canonicalCode.isEmpty {
            record.productCode = canonicalCode
            record.source = "barcode"
        } else if !record.traceCode.hasPrefix("BAR-") {
            record.productCode = nil
        }

        if trackExpiry {
            record.produceDate = produceDateText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? DrugBarcodeHelper.formatISODate(produceDatePicker)
            record.expireDate = LocalSchedule.localDate(expireDateText).map { DrugBarcodeHelper.formatISODate($0) }
                ?? DrugBarcodeHelper.formatISODate(expireDatePicker)
        } else {
            record.produceDate = nil
            record.expireDate = nil
        }

        record.batchNo = batchNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        record.pkgSpec = pkgSpecText.trimmingCharacters(in: .whitespacesAndNewlines)
        record.factoryName = factoryNameText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        record.approvalNumber = approvalNoText.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        record.updatedAt = .now

        if let drug = linkedDrug {
            if syncStockDelta && abs(delta) > 0.0001 {
                let current = (drug.remainingStock?.isFinite == true) ? (drug.remainingStock ?? 0) : 0
                drug.remainingStock = max(0, ((current + delta) * 100).rounded() / 100)
                drug.updatedAt = .now
            }
            let canonical = DrugBarcodeHelper.canonicalDrugCode(codeText)
            if syncCodeToDrug && !canonical.isEmpty {
                drug.drugCode = canonical
                drug.updatedAt = .now
            }
        }

        do {
            try context.save()
            Task { try? await ReminderService.refresh(context: context) }
            onSaved?()
            dismiss()
        } catch {
            self.error = "保存失败：\(error.localizedDescription)"
        }
    }
}
