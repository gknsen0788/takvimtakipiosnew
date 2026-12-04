import UIKit
import WebKit
import AVFoundation
import Vision
import AudioToolbox
import OneSignalFramework

class ViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {

    private var webView: WKWebView!
    private var refreshControl: UIRefreshControl!
    private let appURLString = "https://www.takvimtakip.com.tr/login"

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        view.backgroundColor = UIColor(red: 0x43/255.0, green: 0x38/255.0, blue: 0xca/255.0, alpha: 1.0) // #4338ca header color

        setupWebView()
        setupRefreshControl()
        loadMainURL()
    }

    private func setupWebView() {
        let contentController = WKUserContentController()

        // Inject bridge so web code's `window.AndroidBridge` works seamlessly on iOS too!
        let bridgeScriptSource = """
        if (!window.AndroidBridge) {
            window.AndroidBridge = {
                setSwipeRefreshEnabled: function(enabled) {
                    try {
                        window.webkit.messageHandlers.swipeRefresh.postMessage(Boolean(enabled));
                    } catch(e) {}
                },
                setUserId: function(userId) {
                    try {
                        window.webkit.messageHandlers.setUserId.postMessage(String(userId));
                    } catch(e) {}
                },
                logout: function() {
                    try {
                        window.webkit.messageHandlers.logout.postMessage("");
                    } catch(e) {}
                },
                startTcknScanner: function() {
                    try {
                        window.webkit.messageHandlers.startTcknScanner.postMessage("");
                    } catch(e) {}
                },
                startPassportScanner: function() {
                    try {
                        window.webkit.messageHandlers.startPassportScanner.postMessage("");
                    } catch(e) {}
                }
            };
        }
        """
        let bridgeScript = WKUserScript(source: bridgeScriptSource, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        contentController.addUserScript(bridgeScript)
        contentController.add(self, name: "swipeRefresh")
        contentController.add(self, name: "setUserId")
        contentController.add(self, name: "logout")
        contentController.add(self, name: "startTcknScanner")
        contentController.add(self, name: "startPassportScanner")

        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceVertical = false
        webView.backgroundColor = .systemBackground
        webView.isOpaque = false

        // Custom User-Agent matching app conventions
        webView.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 TakvimTakipNativeIOS/1.0"

        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)

        // Pin to Safe Area or full screen (respecting safe areas)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func setupRefreshControl() {
        refreshControl = UIRefreshControl()
        refreshControl.tintColor = UIColor(red: 0x43/255.0, green: 0x38/255.0, blue: 0xca/255.0, alpha: 1.0)
        refreshControl.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl
    }

    @objc private func handleRefresh() {
        webView.reload()
    }

    private func loadMainURL() {
        if let url = URL(string: appURLString) {
            let request = URLRequest(url: url)
            webView.load(request)
        }
    }

    private func checkAndToggleSwipeRefresh(url: URL?) {
        guard let urlString = url?.absoluteString.lowercased() else { return }

        // Disable pull-to-refresh on calendar/matrix/public-calendar/form screens to avoid accidental reload while dragging
        if urlString.contains("/occupancy-calendar")
            || urlString.contains("/calendar")
            || urlString.contains("/villa/")
            || urlString.contains("/new")
            || urlString.contains("/edit") {
            setSwipeRefreshEnabled(false)
        } else {
            setSwipeRefreshEnabled(true)
        }
    }

    private func setSwipeRefreshEnabled(_ enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if enabled {
                if self.webView.scrollView.refreshControl == nil {
                    self.webView.scrollView.refreshControl = self.refreshControl
                }
            } else {
                if self.refreshControl.isRefreshing {
                    self.refreshControl.endRefreshing()
                }
                self.webView.scrollView.refreshControl = nil
            }
        }
    }

    // MARK: - WKScriptMessageHandler
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "swipeRefresh", let enabled = message.body as? Bool {
            setSwipeRefreshEnabled(enabled)
        } else if message.name == "setUserId", let userId = message.body as? String {
            let cleanId = userId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanId.isEmpty {
                NSLog("[OneSignal] Received User ID: %@", cleanId)
                UserDefaults.standard.set(cleanId, forKey: "takvim_user_id")
                OneSignal.login(cleanId)
            }
        } else if message.name == "logout" {
            NSLog("[OneSignal] User logged out")
            UserDefaults.standard.removeObject(forKey: "takvim_user_id")
            OneSignal.logout()
        } else if message.name == "startTcknScanner" {
            DispatchQueue.main.async { [weak self] in
                self?.launchIdScannerWithPermissionCheck(mode: .tckn)
            }
        } else if message.name == "startPassportScanner" {
            DispatchQueue.main.async { [weak self] in
                self?.launchIdScannerWithPermissionCheck(mode: .passport)
            }
        }
    }

    // MARK: - Native T.C. Kimlik & Passport Scanner (Vision + AVFoundation)
    private func launchIdScannerWithPermissionCheck(mode: IdScanMode) {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            presentIdScanner(mode: mode)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted {
                        self?.presentIdScanner(mode: mode)
                    } else {
                        self?.showCameraPermissionAlert()
                    }
                }
            }
        default:
            showCameraPermissionAlert()
        }
    }

    private func showCameraPermissionAlert() {
        let alert = UIAlertController(
            title: "Kamera İzni Gerekli",
            message: "Kimlik veya pasaport taramak için Ayarlar'dan kamera erişimine izin vermeniz gerekiyor.",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "İptal", style: .cancel))
        alert.addAction(UIAlertAction(title: "Ayarlara Git", style: .default, handler: { _ in
            if let settingsUrl = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(settingsUrl)
            }
        }))
        present(alert, animated: true)
    }

    private func presentIdScanner(mode: IdScanMode) {
        let scannerVC = IdScannerViewController(mode: mode)
        scannerVC.modalPresentationStyle = .fullScreen
        scannerVC.onComplete = { [weak self] tckns in
            guard let self = self, !tckns.isEmpty else { return }
            if let data = try? JSONSerialization.data(withJSONObject: tckns),
               let jsonStr = String(data: data, encoding: .utf8) {
                let js = "if (typeof window.onNativeTcknsScanned === 'function') { window.onNativeTcknsScanned(\(jsonStr)); }"
                DispatchQueue.main.async {
                    self.webView.evaluateJavaScript(js, completionHandler: nil)
                }
            }
        }
        scannerVC.onPassportComplete = { [weak self] passportDict in
            guard let self = self else { return }
            if let data = try? JSONSerialization.data(withJSONObject: passportDict),
               let jsonStr = String(data: data, encoding: .utf8) {
                let js = "if (typeof window.onNativePassportScanned === 'function') { window.onNativePassportScanned(\(jsonStr)); }"
                DispatchQueue.main.async {
                    self.webView.evaluateJavaScript(js, completionHandler: nil)
                }
            }
        }
        present(scannerVC, animated: true)
    }

    // MARK: - WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        checkAndToggleSwipeRefresh(url: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshControl.endRefreshing()
        checkAndToggleSwipeRefresh(url: webView.url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        refreshControl.endRefreshing()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        refreshControl.endRefreshing()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }

        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""

        // Handle WhatsApp Links (wa.me, whatsapp://)
        if scheme == "whatsapp" || host.contains("wa.me") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }

        // Handle Phone (tel:) & Mail (mailto:)
        if scheme == "tel" || scheme == "mailto" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }

        // Internal app links -> load inside webView
        if host.contains("takvimtakip.com.tr") || host.contains("localhost") {
            if navigationAction.targetFrame == nil {
                webView.load(navigationAction.request)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
            return
        }

        // External links -> open in Safari
        if scheme == "http" || scheme == "https" {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
            decisionHandler(.cancel)
            return
        }

        decisionHandler(.allow)
    }

    // MARK: - WKUIDelegate (Window.open / target="_blank" support)
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil {
            if let url = navigationAction.request.url {
                let scheme = url.scheme?.lowercased() ?? ""
                let host = url.host?.lowercased() ?? ""
                if scheme == "whatsapp" || host.contains("wa.me") || scheme == "tel" || scheme == "mailto" {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                } else if host.contains("takvimtakip.com.tr") || host.contains("localhost") {
                    webView.load(navigationAction.request)
                } else if scheme == "http" || scheme == "https" {
                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                }
            }
        }
        return nil
    }

    // MARK: - WKUIDelegate (Native Alerts)
    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        let alert = UIAlertController(title: "TakvimTakip", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Tamam", style: .default, handler: { _ in completionHandler() }))
        present(alert, animated: true)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        let alert = UIAlertController(title: "TakvimTakip", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "İptal", style: .cancel, handler: { _ in completionHandler(false) }))
        alert.addAction(UIAlertAction(title: "Tamam", style: .default, handler: { _ in completionHandler(true) }))
        present(alert, animated: true)
    }
}

enum IdScanMode {
    case tckn
    case passport
}

// =========================================================================
// MARK: - Background Vision OCR Processor (Non-Isolated, Thread-Safe)
// =========================================================================
private final class TcknFrameProcessor: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {

    let mode: IdScanMode
    private var isProcessingFrame = false
    private let tcknRegex = try? NSRegularExpression(pattern: "(?<!\\d)([1-9]\\d{10})(?!\\d)", options: [])
    var onTcknFound: ((String) -> Void)?
    var onPassportFound: (([String: String]) -> Void)?

    init(mode: IdScanMode) {
        self.mode = mode
        super.init()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if isProcessingFrame { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        isProcessingFrame = true

        let request = VNRecognizeTextRequest { [weak self] req, _ in
            defer { self?.isProcessingFrame = false }
            guard let self = self,
                  let observations = req.results as? [VNRecognizedTextObservation] else { return }

            var combinedText = ""
            for obs in observations {
                if let top = obs.topCandidates(1).first {
                    combinedText += top.string + "\n"
                }
            }
            guard !combinedText.isEmpty else { return }

            if self.mode == .passport {
                if let passport = self.extractValidPassport(from: combinedText) {
                    self.onPassportFound?(passport)
                }
            } else {
                if let validTckn = self.extractValidTckn(from: combinedText) {
                    self.onTcknFound?(validTckn)
                }
            }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false

        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .right, options: [:])
        do {
            try handler.perform([request])
        } catch {
            isProcessingFrame = false
        }
    }

    private func extractValidPassport(from rawText: String) -> [String: String]? {
        let rawLines = rawText.components(separatedBy: .newlines)
        var candidates: [String] = []
        for line in rawLines {
            var cleaned = line.uppercased()
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "«", with: "<")
                .replacingOccurrences(of: "»", with: "<")
                .replacingOccurrences(of: "‹", with: "<")
                .replacingOccurrences(of: "›", with: "<")
            cleaned = cleaned.filter { ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") || $0 == "<" }
            if cleaned.count >= 36 {
                candidates.append(cleaned)
            }
        }

        guard candidates.count >= 2 else { return nil }
        for i in 0..<(candidates.count - 1) {
            let l1 = candidates[i]
            let l2 = candidates[i + 1]
            if !l1.hasPrefix("P") { continue }
            if let parsed = Self.parseTd3Pair(l1Raw: l1, l2Raw: l2) {
                return parsed
            }
        }
        return nil
    }

    private static func parseTd3Pair(l1Raw: String, l2Raw: String) -> [String: String]? {
        guard l1Raw.count >= 40, l2Raw.count >= 42 else { return nil }
        let l1 = padOrTrim(l1Raw, to: 44)
        let l2 = padOrTrim(l2Raw, to: 44)
        let l1Chars = Array(l1)
        let l2Chars = Array(l2)
        guard l1Chars.count == 44, l2Chars.count == 44, l1Chars[0] == "P" else { return nil }

        let docNumField = String(l2Chars[0..<9])
        let docCheckChar = normalizeDigitChar(l2Chars[9])
        let nationalityRaw = String(l2Chars[10..<13])
        let dobRaw = normalizeDigitsOnly(String(l2Chars[13..<19]))
        let dobCheckChar = normalizeDigitChar(l2Chars[19])
        let expRaw = normalizeDigitsOnly(String(l2Chars[21..<27]))
        let expCheckChar = normalizeDigitChar(l2Chars[27])

        // Verify ALL 3 ICAO check digits (Doc No + DOB + Expiry)
        guard isValidMrzCheckDigit(docNumField, expected: docCheckChar),
              isValidMrzCheckDigit(dobRaw, expected: dobCheckChar),
              isValidMrzCheckDigit(expRaw, expected: expCheckChar) else {
            return nil
        }

        let dobChars = Array(dobRaw)
        guard dobChars.count == 6,
              let yy = Int(String(dobChars[0..<2])),
              let mm = Int(String(dobChars[2..<4])),
              let dd = Int(String(dobChars[4..<6])),
              mm >= 1, mm <= 12, dd >= 1, dd <= 31 else {
            return nil
        }

        let currentYy = Calendar.current.component(.year, from: Date()) % 100
        let yyyy = (yy > currentYy) ? (1900 + yy) : (2000 + yy)
        let birthDate = String(format: "%04d-%02d-%02d", yyyy, mm, dd)

        let passportNo = docNumField.replacingOccurrences(of: "<", with: "").trimmingCharacters(in: .whitespaces)
        guard passportNo.count >= 4 else { return nil }

        var nat = nationalityRaw.replacingOccurrences(of: "<", with: "").trimmingCharacters(in: .whitespaces)
        if nat == "D" { nat = "DEU" }
        if nat.isEmpty {
            let issuing = String(l1Chars[2..<5]).replacingOccurrences(of: "<", with: "").trimmingCharacters(in: .whitespaces)
            nat = (issuing == "D") ? "DEU" : issuing
        }

        // Clean OCR misread '<' as C/K/E/L inside filler chevrons
        var nameSection = String(l1Chars[5..<44])
        nameSection = nameSection.replacingOccurrences(of: "<[CKEL]<", with: "<<<", options: .regularExpression)
        nameSection = nameSection.replacingOccurrences(of: "<<[CKEL<]+$", with: "<<<<<<", options: .regularExpression)

        guard nameSection.contains("<<") else { return nil }
        let nameParts = nameSection.components(separatedBy: "<<")
        let surname = cleanMrzName(nameParts.first ?? "")
        let givenNames = cleanMrzName(nameParts.count > 1 ? nameParts[1] : "")
        guard isPlausibleName(surname), isPlausibleName(givenNames) else { return nil }

        return [
            "belge_no": passportNo,
            "ulke": nat,
            "ad": givenNames,
            "soyad": surname,
            "dogum_tarihi": birthDate
        ]
    }

    private static func isPlausibleName(_ name: String) -> Bool {
        if name.count < 2 { return false }
        let words = name.components(separatedBy: " ").filter { !$0.isEmpty }
        var hasRealWord = false
        var singleCharCount = 0
        for w in words {
            if w.count >= 2 {
                hasRealWord = true
            } else if w.count == 1 {
                singleCharCount += 1
            }
        }
        return hasRealWord && singleCharCount < 2
    }

    private static func padOrTrim(_ s: String, to length: Int) -> String {
        if s.count >= length {
            return String(s.prefix(length))
        }
        return s + String(repeating: "<", count: length - s.count)
    }

    private static func normalizeDigitChar(_ c: Character) -> Character {
        switch c {
        case "O", "Q", "D": return "0"
        case "I", "L": return "1"
        case "Z": return "2"
        case "S": return "5"
        case "B": return "8"
        default: return c
        }
    }

    private static func normalizeDigitsOnly(_ s: String) -> String {
        return String(s.map { normalizeDigitChar($0) })
    }

    private static func cleanMrzName(_ raw: String) -> String {
        let replaced = raw.replacingOccurrences(of: "<", with: " ")
        let filtered = replaced.map { ($0 >= "A" && $0 <= "Z") || $0 == " " ? $0 : Character(" ") }
        return String(filtered)
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func isValidMrzCheckDigit(_ field: String, expected: Character) -> Bool {
        guard let expectedDigit = expected.wholeNumberValue else { return false }
        let weights = [7, 3, 1]
        var sum = 0
        for (i, c) in field.enumerated() {
            let val: Int
            if let d = c.wholeNumberValue {
                val = d
            } else if c == "<" {
                val = 0
            } else if let ascii = c.asciiValue, ascii >= 65, ascii <= 90 {
                val = Int(ascii - 65) + 10
            } else {
                return false
            }
            sum += val * weights[i % 3]
        }
        return (sum % 10) == expectedDigit
    }

    private func extractValidTckn(from rawText: String) -> String? {
        guard let regex = tcknRegex else { return nil }
        let nsRange = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
        let matches = regex.matches(in: rawText, options: [], range: nsRange)

        for match in matches {
            if let range = Range(match.range(at: 1), in: rawText) {
                let candidate = String(rawText[range])
                if Self.isValidTckn(candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    static func isValidTckn(_ tckn: String) -> Bool {
        let chars = Array(tckn)
        if chars.count != 11 || chars[0] == "0" { return false }
        var d: [Int] = []
        d.reserveCapacity(11)
        for c in chars {
            guard let digit = c.wholeNumberValue else { return false }
            d.append(digit)
        }
        let oddSum = d[0] + d[2] + d[4] + d[6] + d[8]
        let evenSum = d[1] + d[3] + d[5] + d[7]
        var tenth = ((oddSum * 7) - evenSum) % 10
        if tenth < 0 { tenth += 10 }
        if tenth != d[9] { return false }
        let total = d[0..<10].reduce(0, +)
        return (total % 10) == d[10]
    }
}

// =========================================================================
// MARK: - Native iOS Continuous T.C. Kimlik Card Scanner (Vision OCR)
// =========================================================================
class IdScannerViewController: UIViewController {

    private let scanMode: IdScanMode
    var onComplete: (([String]) -> Void)?
    var onPassportComplete: (([String: String]) -> Void)?

    private let captureSession = AVCaptureSession()
    private let videoOutputQueue = DispatchQueue(label: "com.takvimtakip.idscanner.videoQueue", qos: .userInitiated)
    private let frameProcessor: TcknFrameProcessor
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var videoDevice: AVCaptureDevice?
    private var torchEnabled = false
    private var passportDelivered = false

    private var scannedTckns: [String] = []
    private var scannedSet: Set<String> = []
    private var lastCandidateTckn: String?
    private var consecutiveMatchCount = 0
    private var lastDuplicateNoticeTime: TimeInterval = 0
    private var lastPassportKey: String?
    private var passportMatchCount = 0

    init(mode: IdScanMode = .tckn) {
        self.scanMode = mode
        self.frameProcessor = TcknFrameProcessor(mode: mode)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        self.scanMode = .tckn
        self.frameProcessor = TcknFrameProcessor(mode: .tckn)
        super.init(coder: coder)
    }

    // UI Elements
    private let previewContainer = UIView()
    private let guideBox = UIView()
    private let topBar = UIView()
    private let btnClose = UIButton(type: .system)
    private let titleLabel = UILabel()
    private let btnTorch = UIButton(type: .system)

    private let bottomPanel = UIView()
    private let statusBanner = UILabel()
    private let chipsScrollView = UIScrollView()
    private let chipsStackView = UIStackView()
    private let btnFinish = UIButton(type: .system)
    private var chipsHeightConstraint: NSLayoutConstraint?

    override var preferredStatusBarStyle: UIStatusBarStyle {
        return .lightContent
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        frameProcessor.onTcknFound = { [weak self] tckn in
            DispatchQueue.main.async {
                self?.handleDetectedTckn(tckn)
            }
        }
        frameProcessor.onPassportFound = { [weak self] passport in
            DispatchQueue.main.async {
                self?.handleDetectedPassport(passport)
            }
        }
        buildUI()
        setupCamera()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = previewContainer.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        let session = captureSession
        videoOutputQueue.async {
            if !session.isRunning {
                session.startRunning()
            }
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(false)
        let session = captureSession
        videoOutputQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func buildUI() {
        // 1. Camera Preview Container
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.backgroundColor = .black
        view.addSubview(previewContainer)

        // 2. Center Visual Guide Frame (hint only - full frame is scanned)
        guideBox.translatesAutoresizingMaskIntoConstraints = false
        guideBox.backgroundColor = .clear
        guideBox.layer.cornerRadius = 16
        guideBox.layer.borderWidth = 2
        guideBox.layer.borderColor = UIColor.white.withAlphaComponent(0.55).cgColor
        guideBox.isUserInteractionEnabled = false
        view.addSubview(guideBox)

        // 3. Top Overlay Bar
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = UIColor.black.withAlphaComponent(0.7)
        view.addSubview(topBar)

        btnClose.translatesAutoresizingMaskIntoConstraints = false
        btnClose.setTitle("✕", for: .normal)
        btnClose.setTitleColor(.white, for: .normal)
        btnClose.titleLabel?.font = .systemFont(ofSize: 18, weight: .bold)
        btnClose.backgroundColor = UIColor.white.withAlphaComponent(0.2)
        btnClose.layer.cornerRadius = 20
        btnClose.addTarget(self, action: #selector(handleClose), for: .touchUpInside)
        topBar.addSubview(btnClose)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = (scanMode == .passport) ? "Pasaport (MRZ) Tara" : "T.C. Kimlik Kartı Tara"
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
        titleLabel.textAlignment = .center
        topBar.addSubview(titleLabel)

        btnTorch.translatesAutoresizingMaskIntoConstraints = false
        var torchConfig = UIButton.Configuration.filled()
        torchConfig.title = "Fener"
        torchConfig.baseForegroundColor = .white
        torchConfig.baseBackgroundColor = UIColor.white.withAlphaComponent(0.2)
        torchConfig.cornerStyle = .capsule
        torchConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
        torchConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = .systemFont(ofSize: 12, weight: .bold)
            return outgoing
        }
        btnTorch.configuration = torchConfig
        btnTorch.addTarget(self, action: #selector(handleToggleTorch), for: .touchUpInside)
        topBar.addSubview(btnTorch)

        // 4. Bottom Panel
        bottomPanel.translatesAutoresizingMaskIntoConstraints = false
        bottomPanel.backgroundColor = UIColor(red: 0x0f/255.0, green: 0x17/255.0, blue: 0x2a/255.0, alpha: 0.92)
        view.addSubview(bottomPanel)

        statusBanner.translatesAutoresizingMaskIntoConstraints = false
        statusBanner.text = (scanMode == .passport)
            ? "Pasaportun altındaki 2 satırlık MRZ kodunu kameraya tutun"
            : "Kimlik kartını (ön veya arka yüz) kameraya tutun"
        statusBanner.textColor = .white
        statusBanner.font = .systemFont(ofSize: 13, weight: .bold)
        statusBanner.textAlignment = .center
        statusBanner.numberOfLines = 2
        statusBanner.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        statusBanner.layer.cornerRadius = 12
        statusBanner.clipsToBounds = true
        bottomPanel.addSubview(statusBanner)

        chipsScrollView.translatesAutoresizingMaskIntoConstraints = false
        chipsScrollView.showsHorizontalScrollIndicator = false
        chipsScrollView.isHidden = true
        bottomPanel.addSubview(chipsScrollView)

        chipsStackView.translatesAutoresizingMaskIntoConstraints = false
        chipsStackView.axis = .horizontal
        chipsStackView.spacing = 8
        chipsStackView.alignment = .center
        chipsScrollView.addSubview(chipsStackView)

        btnFinish.translatesAutoresizingMaskIntoConstraints = false
        btnFinish.setTitle("Kimlik Bekleniyor...", for: .normal)
        btnFinish.setTitleColor(UIColor(red: 0x94/255.0, green: 0xa3/255.0, blue: 0xb8/255.0, alpha: 1.0), for: .normal)
        btnFinish.titleLabel?.font = .systemFont(ofSize: 14, weight: .bold)
        btnFinish.backgroundColor = UIColor(red: 0x33/255.0, green: 0x41/255.0, blue: 0x55/255.0, alpha: 1.0)
        btnFinish.layer.cornerRadius = 14
        btnFinish.isEnabled = false
        btnFinish.isHidden = (scanMode == .passport)
        btnFinish.addTarget(self, action: #selector(handleFinish), for: .touchUpInside)
        bottomPanel.addSubview(btnFinish)

        let chipsHeight = chipsScrollView.heightAnchor.constraint(equalToConstant: 0)
        chipsHeightConstraint = chipsHeight

        NSLayoutConstraint.activate([
            previewContainer.topAnchor.constraint(equalTo: view.topAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            previewContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            guideBox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            guideBox.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            guideBox.heightAnchor.constraint(equalToConstant: scanMode == .passport ? 140 : 220),
            guideBox.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -35),

            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            btnClose.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
            btnClose.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 12),
            btnClose.bottomAnchor.constraint(equalTo: topBar.bottomAnchor, constant: -12),
            btnClose.widthAnchor.constraint(equalToConstant: 40),
            btnClose.heightAnchor.constraint(equalToConstant: 40),

            btnTorch.centerYAnchor.constraint(equalTo: btnClose.centerYAnchor),
            btnTorch.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -12),
            btnTorch.heightAnchor.constraint(equalToConstant: 36),

            titleLabel.centerYAnchor.constraint(equalTo: btnClose.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: btnClose.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(equalTo: btnTorch.leadingAnchor, constant: -8),

            bottomPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomPanel.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            statusBanner.topAnchor.constraint(equalTo: bottomPanel.topAnchor, constant: 14),
            statusBanner.leadingAnchor.constraint(equalTo: bottomPanel.leadingAnchor, constant: 16),
            statusBanner.trailingAnchor.constraint(equalTo: bottomPanel.trailingAnchor, constant: -16),
            statusBanner.heightAnchor.constraint(greaterThanOrEqualToConstant: 38),

            chipsScrollView.topAnchor.constraint(equalTo: statusBanner.bottomAnchor, constant: 10),
            chipsScrollView.leadingAnchor.constraint(equalTo: bottomPanel.leadingAnchor, constant: 16),
            chipsScrollView.trailingAnchor.constraint(equalTo: bottomPanel.trailingAnchor, constant: -16),
            chipsHeight,

            chipsStackView.topAnchor.constraint(equalTo: chipsScrollView.topAnchor),
            chipsStackView.leadingAnchor.constraint(equalTo: chipsScrollView.leadingAnchor),
            chipsStackView.trailingAnchor.constraint(equalTo: chipsScrollView.trailingAnchor),
            chipsStackView.bottomAnchor.constraint(equalTo: chipsScrollView.bottomAnchor),
            chipsStackView.heightAnchor.constraint(equalTo: chipsScrollView.heightAnchor),

            btnFinish.topAnchor.constraint(equalTo: chipsScrollView.bottomAnchor, constant: 12),
            btnFinish.leadingAnchor.constraint(equalTo: bottomPanel.leadingAnchor, constant: 16),
            btnFinish.trailingAnchor.constraint(equalTo: bottomPanel.trailingAnchor, constant: -16),
            btnFinish.heightAnchor.constraint(equalToConstant: 48),
            btnFinish.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14)
        ])
    }

    private func setupCamera() {
        captureSession.beginConfiguration()
        captureSession.sessionPreset = .hd1280x720

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            return
        }

        videoDevice = device
        captureSession.addInput(input)

        if device.isFocusModeSupported(.continuousAutoFocus) {
            try? device.lockForConfiguration()
            device.focusMode = .continuousAutoFocus
            device.unlockForConfiguration()
        }

        let videoOutput = AVCaptureVideoDataOutput()
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(frameProcessor, queue: videoOutputQueue)
        if captureSession.canAddOutput(videoOutput) {
            captureSession.addOutput(videoOutput)
        }

        captureSession.commitConfiguration()

        let layer = AVCaptureVideoPreviewLayer(session: captureSession)
        layer.videoGravity = .resizeAspectFill
        layer.frame = previewContainer.bounds
        previewContainer.layer.addSublayer(layer)
        previewLayer = layer
    }

    private func setTorch(_ enabled: Bool) {
        guard let device = videoDevice, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            if enabled {
                try device.setTorchModeOn(level: 1.0)
            } else {
                device.torchMode = .off
            }
            device.unlockForConfiguration()
            torchEnabled = enabled
        } catch {
            // ignore
        }
    }

    @objc private func handleToggleTorch() {
        guard let device = videoDevice, device.hasTorch else { return }
        let nextState = !torchEnabled
        setTorch(nextState)
        var torchConfig = btnTorch.configuration ?? UIButton.Configuration.filled()
        torchConfig.title = torchEnabled ? "Fener Açık" : "Fener"
        torchConfig.baseBackgroundColor = torchEnabled
            ? UIColor(red: 0xd9/255.0, green: 0x77/255.0, blue: 0x06/255.0, alpha: 1.0)
            : UIColor.white.withAlphaComponent(0.2)
        btnTorch.configuration = torchConfig
    }

    @objc private func handleClose() {
        dismiss(animated: true)
    }

    @objc private func handleFinish() {
        let result = scannedTckns
        dismiss(animated: true) { [weak self] in
            self?.onComplete?(result)
        }
    }

    private func handleDetectedPassport(_ passport: [String: String]) {
        if passportDelivered { return }

        let key = "\(passport["belge_no"] ?? "")|\(passport["ulke"] ?? "")|\(passport["dogum_tarihi"] ?? "")|\(passport["ad"] ?? "")|\(passport["soyad"] ?? "")"
        if key == lastPassportKey {
            passportMatchCount += 1
        } else {
            lastPassportKey = key
            passportMatchCount = 1
        }
        if passportMatchCount < 2 { return }

        passportDelivered = true

        let displayName = "\(passport["ad"] ?? "") \(passport["soyad"] ?? "")".trimmingCharacters(in: .whitespaces)
        let docNo = passport["belge_no"] ?? ""

        triggerFeedback()
        statusBanner.text = "✓ \(displayName) (\(docNo)) okundu!"
        statusBanner.backgroundColor = UIColor(red: 0x05/255.0, green: 0x96/255.0, blue: 0x69/255.0, alpha: 1.0)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.dismiss(animated: true) {
                self?.onPassportComplete?(passport)
            }
        }
    }

    private func handleDetectedTckn(_ tckn: String) {
        if scannedSet.contains(tckn) {
            let now = Date().timeIntervalSince1970
            if now - lastDuplicateNoticeTime > 2.0 {
                lastDuplicateNoticeTime = now
                statusBanner.text = "Bu kimlik zaten eklendi (\(tckn)) — Sıradakini gösterin"
                statusBanner.backgroundColor = UIColor(red: 0xb4/255.0, green: 0x53/255.0, blue: 0x09/255.0, alpha: 1.0)
            }
            return
        }

        // 2-frame consecutive stability check
        if tckn == lastCandidateTckn {
            consecutiveMatchCount += 1
        } else {
            lastCandidateTckn = tckn
            consecutiveMatchCount = 1
        }

        if consecutiveMatchCount >= 2 {
            lastCandidateTckn = nil
            consecutiveMatchCount = 0
            scannedSet.insert(tckn)
            scannedTckns.append(tckn)
            lastDuplicateNoticeTime = Date().timeIntervalSince1970

            triggerFeedback()
            statusBanner.text = "✓ \(tckn) eklendi! Sıradaki kimliği gösterin..."
            statusBanner.backgroundColor = UIColor(red: 0x05/255.0, green: 0x96/255.0, blue: 0x69/255.0, alpha: 1.0)
            refreshChipsUI()
        }
    }

    private func triggerFeedback() {
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
        AudioServicesPlaySystemSound(1057)
    }

    private func refreshChipsUI() {
        for sub in chipsStackView.arrangedSubviews {
            chipsStackView.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        if scannedTckns.isEmpty {
            chipsScrollView.isHidden = true
            chipsHeightConstraint?.constant = 0
            btnFinish.isEnabled = false
            btnFinish.setTitle("Kimlik Bekleniyor...", for: .normal)
            btnFinish.setTitleColor(UIColor(red: 0x94/255.0, green: 0xa3/255.0, blue: 0xb8/255.0, alpha: 1.0), for: .normal)
            btnFinish.backgroundColor = UIColor(red: 0x33/255.0, green: 0x41/255.0, blue: 0x55/255.0, alpha: 1.0)
            return
        }

        chipsScrollView.isHidden = false
        chipsHeightConstraint?.constant = 36

        for (idx, tc) in scannedTckns.enumerated() {
            let chipBtn = UIButton(type: .system)
            var chipConfig = UIButton.Configuration.filled()
            chipConfig.title = "#\(idx + 1)  \(tc)  ✕"
            chipConfig.baseForegroundColor = .white
            chipConfig.baseBackgroundColor = UIColor(red: 0x1e/255.0, green: 0x29/255.0, blue: 0x3b/255.0, alpha: 1.0)
            chipConfig.background.cornerRadius = 10
            chipConfig.background.strokeColor = UIColor(red: 0x63/255.0, green: 0x66/255.0, blue: 0xf1/255.0, alpha: 1.0)
            chipConfig.background.strokeWidth = 1
            chipConfig.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
            chipConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var outgoing = incoming
                outgoing.font = .monospacedSystemFont(ofSize: 12, weight: .bold)
                return outgoing
            }
            chipBtn.configuration = chipConfig
            chipBtn.tag = idx
            chipBtn.addTarget(self, action: #selector(handleRemoveChip(_:)), for: .touchUpInside)
            chipsStackView.addArrangedSubview(chipBtn)
        }

        btnFinish.isEnabled = true
        btnFinish.setTitle("Tamam — \(scannedTckns.count) Kimliği Aktar", for: .normal)
        btnFinish.setTitleColor(.white, for: .normal)
        btnFinish.backgroundColor = UIColor(red: 0x4f/255.0, green: 0x46/255.0, blue: 0xe5/255.0, alpha: 1.0)

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let rightOffset = max(0, self.chipsScrollView.contentSize.width - self.chipsScrollView.bounds.width)
            self.chipsScrollView.setContentOffset(CGPoint(x: rightOffset, y: 0), animated: true)
        }
    }

    @objc private func handleRemoveChip(_ sender: UIButton) {
        let idx = sender.tag
        guard idx >= 0 && idx < scannedTckns.count else { return }
        let removed = scannedTckns.remove(at: idx)
        scannedSet.remove(removed)
        refreshChipsUI()
    }
}
