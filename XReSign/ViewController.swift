//
//  ViewController.swift
//  XReSign
//
//  Copyright © 2019 xndrs. All rights reserved.
//

import Cocoa
import UniformTypeIdentifiers

class ViewController: NSViewController, NSControlTextEditingDelegate {
    let kLastProvisioningPathKey = "kLastProvisioningPathKey"
    let kEntitlementsPathKey = "kEntitlementsPathKey"
    let kLastBundleIdKey = "kLastBundleIdKey"
    let kLastCertificateKey = "kLastCertificateKey"

    @IBOutlet var textFieldIpaPath: NSTextField!
    @IBOutlet var textFieldProvisioningPath: NSTextField!
    @IBOutlet var textFieldEntitlementsPath: NSTextField!

    @IBOutlet var textFieldBundleId: NSTextField!
    @IBOutlet weak var textFieldBuild: NSTextField!
    @IBOutlet weak var textFieldDisplayName: NSTextField!
    @IBOutlet weak var textFieldVersion: NSTextField!
    @IBOutlet var comboBoxKeychains: NSComboBox!
    @IBOutlet var comboBoxCertificates: NSComboBox!
    @IBOutlet var buttonChangeBundleId: NSButton!
    @IBOutlet var buttonResign: NSButton!
    @IBOutlet var progressIndicator: NSProgressIndicator!
    @IBOutlet var textViewLog: NSTextView!

    fileprivate struct SigningCertificate {
        let commonName: String
        let status: String

        var displayName: String {
            "\(commonName) (\(status))"
        }
    }

    fileprivate var certificates: [SigningCertificate] = []
    fileprivate var keychains: [String: String] = [:]
    fileprivate var tempDir: String?
    private let certificatePlaceholder = "Select a signing certificate"
    private let certificateLoadingPlaceholder = "Loading certificates..."
    private var progressObserver: NSObjectProtocol!
    private var terminateObserver: NSObjectProtocol!
    private var copyBundleIDObserver: NSObjectProtocol?

    // MARK: - Main

    override func viewDidLoad() {
        super.viewDidLoad()

        copyBundleIDObserver = NotificationCenter.default.addObserver(forName: .copyBundleIDRequested, object: nil, queue: .main) { [weak self] _ in
            self?.copyBundleIDToPasteboard()
        }

        if let defaultProvisioning = UserDefaults.standard.string(forKey: kLastProvisioningPathKey) {
            textFieldProvisioningPath.stringValue = defaultProvisioning
        }
        if let defaultEntitlements = UserDefaults.standard.string(forKey: kEntitlementsPathKey) {
            textFieldEntitlementsPath.stringValue = defaultEntitlements
        }
        if let lastIdentifier = UserDefaults.standard.string(forKey: kLastBundleIdKey) {
            textFieldBundleId.stringValue = lastIdentifier
        }
        apppendLog(message: """
            XReSign allows you to (re)sign unencrypted ipa-file with certificate for which you hold the corresponding private key.

            1. Drag or browse .ipa file to the top box.
            2. Drag or browse provisioning profile to the second box. (Optional)
            3. Drag or browse entitlements plist to the third box. (Optional)
            4. In the next box your can change the app bundle identifier. (Optional)
            5. Select signing certificate from Keychain Access in the bottom box.
            6. Click ReSign! The resigned file will be saved in the same folder as the original file.

            NOTE: Pay attention to the right pair between signing certificate and provisioning profile.
            """)

        textFieldIpaPath.delegate = self
        loadKeychains()
    }

    deinit {
        copyBundleIDObserver.map { NotificationCenter.default.removeObserver($0) }
    }

    override var representedObject: Any? {
        didSet {
            // Update the view, if already loaded.
        }
    }

    private func copyBundleIDToPasteboard() {
        guard let textToCopy = textFieldBundleId.placeholderString, !textToCopy.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(textToCopy, forType: .string)
    }

    private func clearLog() {
        DispatchQueue.main.async {
            self.textViewLog.string = ""
        }
    }

    private func apppendLog(message: String) {
        if message.count == 0 {
            return
        }

        DispatchQueue.main.async {
            var text: String
            if self.textViewLog.string.isEmpty {
                text = message
            } else {
                text = self.textViewLog.string.appending("\n")
                if let ch = message.last, ch.isNewline {
                    text.append(String(message.dropLast()))
                } else {
                    text.append(message)
                }
            }

            self.textViewLog.string = text
            self.textViewLog.scrollRangeToVisible(NSMakeRange(text.count, 0))
        }
    }

    // MARK: - IPA/ZIP Path Change - Update Placeholders from Info.plist

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField, field === textFieldIpaPath else { return }
        updatePlaceholdersFromPath(textFieldIpaPath.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func updatePlaceholdersFromPath(_ path: String) {
        let ext = (path as NSString).pathExtension.lowercased()
        guard (ext == "ipa" || ext == "zip") && FileManager.default.fileExists(atPath: path) else {
            restoreDefaultPlaceholders()
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.extractAndApplyPlaceholders(from: path)
        }
    }


    private func extractAndApplyPlaceholders(from path: String) {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try? FileManager.default.removeItem(at: tempDir)
        guard (try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)) != nil else { return }

        let unzipTask = Process()
        unzipTask.launchPath = "/usr/bin/unzip"
        unzipTask.arguments = ["-j", "-o", "-q", "-d", tempDir.path, path, "Payload/*.app/Info.plist"]
        unzipTask.launch()
        unzipTask.waitUntilExit()
        guard unzipTask.terminationStatus == 0 else { return }

        let plistURL = tempDir.appendingPathComponent("Info.plist")
        guard FileManager.default.fileExists(atPath: plistURL.path),
              let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else { return }

        let bundleId = plist["CFBundleIdentifier"] as? String ?? ""
        let displayName = plist["CFBundleDisplayName"] as? String
            ?? plist["CFBundleName"] as? String ?? ""
        let version = plist["CFBundleShortVersionString"] as? String ?? ""
        let build = plist["CFBundleVersion"] as? String ?? ""

        DispatchQueue.main.async { [weak self] in
            self?.textFieldBundleId.stringValue = bundleId
            self?.textFieldDisplayName.placeholderString = displayName
            self?.textFieldVersion.placeholderString = version
            self?.textFieldBuild.placeholderString = build
        }
    }

    private func restoreDefaultPlaceholders() {
        textFieldBundleId.placeholderString = "com.domainname.appname"
        textFieldDisplayName.placeholderString = "App Name"
        textFieldVersion.placeholderString = "1.0.0"
        textFieldBuild.placeholderString = "1"
    }

    // MARK: - Keychains

    private func loadKeychains() {
        DispatchQueue.global().async {
            let task: Process = Process()
            let pipe: Pipe = Pipe()

            task.launchPath = "/usr/bin/security"
            task.arguments = ["list-keychains"]
            task.standardOutput = pipe
            task.standardError = pipe

            let handle = pipe.fileHandleForReading
            task.launch()
            self.parseKeychainsFrom(data: handle.readDataToEndOfFile())
        }
    }

    private func parseKeychainsFrom(data: Data) {
        let buffer = String(data: data, encoding: String.Encoding.utf8)!
        var map: [String: String] = [:]
        let characterSet = NSMutableCharacterSet.whitespace()
        characterSet.addCharacters(in: "\"")

        buffer.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: characterSet as CharacterSet)
            let name = (trimmed as NSString).lastPathComponent
            map[name] = trimmed
        }

        DispatchQueue.main.sync {
            self.keychains = map
            self.comboBoxKeychains.reloadData()
            // load default for login.keychain-db
            map.enumerated().forEach { arg0 in
                let (offset, (key, _)) = arg0
                if key.localizedStandardContains("login.") {
                    self.comboBoxKeychains.selectItem(at: offset)
                }
            }
        }
    }

    // MARK: - Certificates

    private func setCertificateComboPlaceholder(_ text: String) {
        comboBoxCertificates.placeholderString = text
    }

    private func loadCertificatesFromKeychain(_ keychain: String) {
        DispatchQueue.main.async {
            self.certificates = []
            self.setCertificateComboPlaceholder(self.certificateLoadingPlaceholder)
        }

        DispatchQueue.global().async {
            let task: Process = Process()
            let pipe: Pipe = Pipe()

            task.launchPath = "/usr/bin/security"
            task.arguments = ["find-identity", "-v", "-p", "codesigning", keychain]
            task.standardOutput = pipe
            task.standardError = pipe

            let handle = pipe.fileHandleForReading
            task.launch()
            let validatedCertificates = self.parseCertificates(from: handle.readDataToEndOfFile())

            DispatchQueue.main.async {
                self.certificates = validatedCertificates
                self.setCertificateComboPlaceholder(self.certificatePlaceholder)
                self.comboBoxCertificates.isEnabled = true
                self.comboBoxCertificates.reloadData()
                if let lastCert = UserDefaults.standard.string(forKey: self.kLastCertificateKey),
                   let index = self.certificates.firstIndex(where: { $0.commonName == lastCert }) {
                    self.comboBoxCertificates.selectItem(at: index)
                } else {
                    self.comboBoxCertificates.deselectItem(at: self.comboBoxCertificates.indexOfSelectedItem)
                }
            }
        }
    }

    private func parseCertificates(from data: Data) -> [SigningCertificate] {
        let buffer = String(data: data, encoding: String.Encoding.utf8)!
        var names: [String] = []

        buffer.enumerateLines { line, _ in
            // default output line format for security command:
            // 1) E00D4E3D3272ABB655CDE0C1CF53891210BAF4B8 "iPhone Developer: XXXXXXXXXX (YYYYYYYYYY)"
            let components = line.components(separatedBy: "\"")
            if components.count > 2 {
                let commonName = components[components.count - 2]
                names.append(commonName)
            }
        }

        names.sort(by: { $0 < $1 })
        return names.map { commonName -> SigningCertificate in
            let status = self.validationStatus(for: commonName)
            return SigningCertificate(commonName: commonName, status: status)
        }
    }

    private func certificate(by commonName: String) -> SecCertificate? {
        let query: [String: Any] = [kSecClass as String: kSecClassCertificate,
                                    kSecAttrLabel as String: commonName,
                                    kSecReturnRef as String: kCFBooleanTrue!]

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else {
            return nil
        }
        return (item as! SecCertificate)
    }

    private func configureTrustForNetworkValidation(_ trust: SecTrust) {
        if let revocationPolicy = SecPolicyCreateRevocation(
            kSecRevocationUseAnyAvailableMethod | kSecRevocationRequirePositiveResponse
        ) {
            if let codeSigningPolicy = SecPolicyCreateWithProperties(kSecPolicyAppleCodeSigning, nil) {
                SecTrustSetPolicies(trust, [codeSigningPolicy, revocationPolicy] as CFArray)
            }
        }

        SecTrustSetAnchorCertificatesOnly(trust, false)
        SecTrustSetNetworkFetchAllowed(trust, true)

        let options: SecTrustOptionFlags = [
            .fetchIssuerFromNet,
            .requireRevPerCert
        ]
        SecTrustSetOptions(trust, options)
    }

    private func trustResultDescription(_ value: Int) -> String {
        switch value {
        case 0: return "Invalid (not evaluated or invalid state)"
        case 1: return "Proceed (explicitly trusted)"
        case 2: return "Confirm (deprecated)"
        case 3: return "Deny (explicitly distrusted)"
        case 4: return "Unspecified (evaluation passed)"
        case 5: return "RecoverableTrustFailure (chain/policy/revocation issue)"
        case 6: return "FatalTrustFailure"
        case 7: return "OtherError"
        default: return "Unknown (\(value))"
        }
    }

    private func revocationCheckedDescription(_ checked: Bool) -> String {
        checked
            ? "true (revocation checked, not revoked)"
            : "false (revocation status unavailable, e.g. network timeout)"
    }

    private func printTrustEvaluationResult(_ trust: SecTrust, for commonName: String) {
        guard let result = SecTrustCopyResult(trust) as? [String: Any] else {
            print("[Trust] \(commonName): no result available")
            return
        }

        print("[Trust] \(commonName):")
        if let date = result[kSecTrustEvaluationDate as String] {
            print("  EvaluationDate: \(date)")
        }
        if let revoked = result[kSecTrustRevocationChecked as String] as? Bool {
            print("  RevocationChecked: \(revocationCheckedDescription(revoked))")
        }
        if let validUntil = result[kSecTrustRevocationValidUntilDate as String] {
            print("  RevocationValidUntil: \(validUntil)")
        }
        if let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] {
            print("  Chain length: \(chain.count)")
        }
        if let resultValue = result[kSecTrustResultValue as String] as? NSNumber {
            let value = resultValue.intValue
            print("  ResultValue: \(value) - \(trustResultDescription(value))")
        }
    }

    private func validationStatus(for commonName: String) -> String {
        guard let certificate = certificate(by: commonName) else {
            return "🔴Invalid"
        }

        guard let policy = SecPolicyCreateWithProperties(kSecPolicyAppleCodeSigning, nil) else {
            return "🔴Invalid"
        }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificate, policy, &trust) == errSecSuccess,
              let trust else {
            return "🔴Invalid"
        }

        configureTrustForNetworkValidation(trust)

        var error: CFError?
        let isValid = SecTrustEvaluateWithError(trust, &error)
        printTrustEvaluationResult(trust, for: commonName)

        if isValid {
            return "🟢Valid"
        }

        if let message = (error as Error?)?.localizedDescription.lowercased() {
            if message.contains("expired") {
                return "🔴Expired"
            }
            if message.contains("revoked") {
                return "🔴Revoked"
            }
        }
        return "🟡Invalid"
    }

    private func organizationUnitFromCertificate(by name: String) -> String? {
        guard let certificate = certificate(by: name) else {
            return nil
        }

        let keys = [kSecOIDX509V1SubjectName] as CFArray
        guard let subjectValue = SecCertificateCopyValues(certificate, keys, nil) else {
            return nil
        }

        if let subjectDict = subjectValue as? [String: Any] {
            let rootDict = subjectDict["\(kSecOIDX509V1SubjectName)"] as? [String: Any]
            if let values = rootDict?["value"] as? [Any] {
                for value in values {
                    if let dict = value as? [String: Any] {
                        if let label = dict["label"] as? String, let value = dict["value"] as? String {
                            if label.compare("\(kSecOIDOrganizationalUnitName)") == .orderedSame {
                                return value
                            }
                        }
                    }
                }
            }
        }
        return nil
    }

    private func teamIdentifierFromProvisioning(path provisioningPath: String) -> String? {
        guard let launchPath = Bundle.main.path(forResource: "entitlements", ofType: "sh") else {
            showAlertWith(title: nil, message: "Can not find entitlements script to run", style: .critical)
            return nil
        }

        guard let _ = tempDir else {
            showAlertWith(title: nil, message: "Internal error. No temporary directory for script.", style: .critical)
            return nil
        }

        let task: Process = Process()
        let pipe: Pipe = Pipe()

        task.launchPath = "/bin/sh"
        task.arguments = [launchPath, provisioningPath, tempDir!]
        task.standardOutput = pipe
        task.standardError = pipe

        let handle = pipe.fileHandleForReading
        task.launch()

        let data = handle.readDataToEndOfFile()
        let buffer = String(data: data, encoding: String.Encoding.utf8)!

        if let _ = buffer.range(of: "SUCCESS") {
            let path = "\(tempDir!)/entitlements.plist"
            if FileManager.default.fileExists(atPath: path) {
                if let plist = NSDictionary(contentsOfFile: path) {
                    if let teamIdentifier = plist["com.apple.developer.team-identifier"] as? String {
                        return teamIdentifier
                    }
                }
            }
        }
        return nil
    }

    private func signIpaWith(path ipaPath: String, developer: String, provisioning: String, bundle: String?, entitlementsPath: String?, displayName: String?, version: String?, build: String?) {
        guard let launchPath = Bundle.main.path(forResource: "xresign", ofType: "sh") else {
            showAlertWith(title: nil, message: "Can not find resign script to run", style: .critical)
            return
        }

        clearLog()

        buttonResign.isEnabled = false
        progressIndicator.isHidden = false
        progressIndicator.startAnimation(nil)

        var args = [launchPath, "-s", ipaPath, "-c", developer, "-p", provisioning, "-b", bundle ?? "", "-e", entitlementsPath ?? ""]
        if let d = displayName, !d.isEmpty {
            args.append(contentsOf: ["-d", d])
        }
        if let v = version, !v.isEmpty {
            args.append(contentsOf: ["-v", v])
        }
        if let n = build, !n.isEmpty {
            args.append(contentsOf: ["-n", n])
        }

        let task: Process = Process()
        let pipe: Pipe = Pipe()

        task.launchPath = "/bin/sh"
        task.arguments = args
        task.standardOutput = pipe
        task.standardError = pipe

        let handle = pipe.fileHandleForReading
        handle.waitForDataInBackgroundAndNotify()

        progressObserver = NotificationCenter.default.addObserver(forName: NSNotification.Name.NSFileHandleDataAvailable,
                                                                  object: handle, queue: nil) {  notification -> Void in
            let data = handle.availableData
            if data.count > 0 {
                if let message = NSString(data: data, encoding: String.Encoding.utf8.rawValue) {
                    self.apppendLog(message: message as String)
                }
                handle.waitForDataInBackgroundAndNotify()
            } else {
                NotificationCenter.default.removeObserver(self.progressObserver!)
            }
        }

        terminateObserver = NotificationCenter.default.addObserver(forName: Process.didTerminateNotification,
                                                                   object: task, queue: nil) { notification -> Void in
            NotificationCenter.default.removeObserver(self.terminateObserver!)
            DispatchQueue.main.async {
                self.buttonResign.isEnabled = true
                self.progressIndicator.stopAnimation(nil)
                self.progressIndicator.isHidden = true
            }
        }

        task.launch()
    }

    // MARK: - Entitlements

    @discardableResult
    private func runUnzip(path: String, destination: String, entries: [String], junkPaths: Bool = true, excludeDeepPaths: Bool = true) -> Bool {
        guard !entries.isEmpty else { return false }
        var arguments = junkPaths ? ["-u", "-j", "-o", "-q"] : ["-o", "-q"]
        arguments += ["-d", destination, path]
        arguments += entries
        if excludeDeepPaths {
            arguments += ["-x", "*/*/*/*"]
        }
        let task = Process()
        task.launchPath = "/usr/bin/unzip"
        task.arguments = arguments
        task.launch()
        task.waitUntilExit()
        return task.terminationStatus == 0
    }

    private func writeEntitlementsFromExecutable(at executablePath: String, to outputPath: String) -> Bool {
        guard let codesignData = codesignEntitlementsDataFromApp(bundlePath: executablePath),
              let entitlements = try? PropertyListSerialization.propertyList(from: codesignData, options: [], format: nil) as? NSDictionary else {
            return false
        }
        return entitlements.write(toFile: outputPath, atomically: true)
    }

    private func bundleExecutable(from infoPlistPath: String) -> String? {
        guard let plistData = try? Data(contentsOf: URL(fileURLWithPath: infoPlistPath)),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return plist["CFBundleExecutable"] as? String
    }

    private func findBundleInfoPlists(in directory: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(atPath: directory) else { return [] }
        var result: [String] = []
        for case let item as String in enumerator {
            let isAppex = item.hasSuffix(".appex/Info.plist")
            let isWatchApp = item.contains("/Watch/")
                && item.hasSuffix(".app/Info.plist")
                && !item.contains(".appex/")
            guard isAppex || isWatchApp else { continue }
            result.append((directory as NSString).appendingPathComponent(item))
        }
        return result
    }

    private func extractEntitlementsFromIPA(path: String, to entitlementsDir: NSString) -> [String] {
        var savedFiles: [String] = []

        // 1. 只解压主程序 embedded.mobileprovision 和 Info.plist
        runUnzip(path: path, destination: entitlementsDir as String, entries: [
            "Payload/*.app/embedded.mobileprovision",
            "Payload/*.app/Info.plist"
        ])

        let mainInfoPlistPath = entitlementsDir.appendingPathComponent("Info.plist")
        guard let mainExecutable = bundleExecutable(from: mainInfoPlistPath) else { return [] }

        // 2. 只解压主程序可执行文件，再从可执行文件读取 entitlements
        let mainExecutableEntry = (NSString("Payload/*.app/")).appendingPathComponent(mainExecutable)
        if runUnzip(path: path, destination: entitlementsDir as String, entries: [mainExecutableEntry]) {
            let executablePath = entitlementsDir.appendingPathComponent(mainExecutable)
            let outputPath = entitlementsDir.appendingPathComponent("entitlements.plist")
            if writeEntitlementsFromExecutable(at: executablePath, to: outputPath) {
                savedFiles.append(outputPath)
            }
            try? FileManager.default.removeItem(atPath: executablePath)
        }

        // 3. 解压扩展 / Watch App 的 Info.plist（保留路径，避免互相覆盖）
        let bundlePlistDir = entitlementsDir.appendingPathComponent("bundle-plists")
        try? FileManager.default.removeItem(atPath: bundlePlistDir)
        defer { try? FileManager.default.removeItem(atPath: bundlePlistDir) }

        runUnzip(path: path, destination: bundlePlistDir, entries: [
            "Payload/*.app/PlugIns/*.appex/Info.plist",
            "Payload/*.app/Extensions/*.appex/Info.plist",
            "Payload/*.app/Watch/*.app/Info.plist",
            "Payload/*.app/Watch/*.app/PlugIns/*.appex/Info.plist",
            "Payload/*.app/Watch/*.app/Extensions/*.appex/Info.plist"
        ], junkPaths: false, excludeDeepPaths: false)

        for localInfoPlistPath in findBundleInfoPlists(in: bundlePlistDir) {
            guard let bundleExecutable = bundleExecutable(from: localInfoPlistPath) else { continue }

            let relativePath = String(localInfoPlistPath.dropFirst(bundlePlistDir.count + 1))
            let bundlePrefix = (relativePath as NSString).deletingLastPathComponent
            let bundleFolderName = (bundlePrefix as NSString).lastPathComponent
            let bundleExecutableEntry = (bundlePrefix as NSString).appendingPathComponent(bundleExecutable)
            let outputPath = entitlementsDir.appendingPathComponent("\(bundleFolderName).entitlements.plist")

            guard runUnzip(path: path, destination: entitlementsDir as String, entries: [bundleExecutableEntry], excludeDeepPaths: false) else { continue }

            let executablePath = entitlementsDir.appendingPathComponent(bundleExecutable)
            guard FileManager.default.fileExists(atPath: executablePath) else { continue }
            if writeEntitlementsFromExecutable(at: executablePath, to: outputPath) {
                savedFiles.append(outputPath)
            }
            try? FileManager.default.removeItem(atPath: executablePath)
        }

        return savedFiles
    }

    func codesignEntitlementsDataFromApp(bundlePath: String) -> Data? {
        // codesign -d --entitlements - --xml <binary>  (:- is deprecated)
        let codesignTask: Process = Process()
        let pipe: Pipe = Pipe()

        codesignTask.launchPath = "/usr/bin/codesign"
        codesignTask.standardOutput = pipe
        // stderr has diagnostic output; don't merge with stdout or plist parsing breaks
        codesignTask.arguments = ["-d", bundlePath, "--entitlements", "-", "--xml"]

        codesignTask.launch()
        let pipeData = pipe.fileHandleForReading.readDataToEndOfFile()
        codesignTask.waitUntilExit()
        return pipeData.isEmpty ? nil : pipeData
    }

    // MARK: - Actions

    @IBAction func actionBrowseIpa(_ sender: Any) {
        let openPanel = NSOpenPanel()
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.canCreateDirectories = false
        openPanel.canChooseFiles = true
        openPanel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .zip, .zip]
        openPanel.begin { (result) -> Void in
            if result == .OK, let path = openPanel.url?.path {
                self.textFieldIpaPath.stringValue = path
                self.updatePlaceholdersFromPath(path)
            }
        }
    }

    @IBAction func actionGetEntitlements(_ sender: Any) {
        let openPanel = NSOpenPanel()
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.canCreateDirectories = false
        openPanel.canChooseFiles = true
        openPanel.allowedContentTypes = [UTType(filenameExtension: "ipa") ?? .zip, UTType(filenameExtension: "mobileprovision") ?? .data]
        openPanel.begin { (result) -> Void in
            if result == .OK {
                if let path = openPanel.url?.path {
                    handleSelectedFile(path: path)
                }
            }
        }

        func handleSelectedFile(path: String) {
            let filePath = path as NSString
            let ipaDir = URL(fileURLWithPath: path).deletingLastPathComponent().path as NSString
            let entitlementsDir = ipaDir.appendingPathComponent("entitlements") as NSString

            if !FileManager.default.fileExists(atPath: String(entitlementsDir)) {
                //            try? FileManager.default.removeItem(atPath: String(currentTempDirFolder))
                try? FileManager.default.createDirectory(atPath: String(entitlementsDir), withIntermediateDirectories: true, attributes: nil)
            }

            if filePath.pathExtension.lowercased() == "ipa" {
                DispatchQueue.global(qos: .userInitiated).async {
                    let savedFiles = self.extractEntitlementsFromIPA(path: path, to: entitlementsDir)
                    DispatchQueue.main.async {
                        if savedFiles.isEmpty {
                            self.showAlertWith(title: nil, message: "Failed to extract entitlements from IPA", style: .critical)
                            return
                        }
                        let message = savedFiles.count == 1
                            ? String(format: "get entitlements to %@", savedFiles[0])
                            : String(format: "get %d entitlements files to %@", savedFiles.count, entitlementsDir)
                        self.showAlertWith(title: nil, message: message, style: .informational)
                        NSWorkspace.shared.open(URL(fileURLWithPath: entitlementsDir as String))
                    }
                }
            } else if filePath.pathExtension.lowercased() == "mobileprovision" {
                guard let launchPath = Bundle.main.path(forResource: "entitlements", ofType: "sh") else {
                    showAlertWith(title: nil, message: "Can not find entitlements script to run", style: .critical)
                    return
                }

                DispatchQueue.global().async {
                    let task: Process = Process()
                    let pipe: Pipe = Pipe()

                    task.launchPath = "/bin/sh"
                    task.arguments = [launchPath, path, entitlementsDir as String]
                    task.standardOutput = pipe
                    task.standardError = pipe

                    let handle = pipe.fileHandleForReading
                    task.launch()

                    let data = handle.readDataToEndOfFile()
                    let buffer = String(data: data, encoding: String.Encoding.utf8)!
                    print("\(buffer)")

                    var success = false
                    if let _ = buffer.range(of: "SUCCESS") {
                        success = true
                    }
                    DispatchQueue.main.async {
                        if success {
                            self.showAlertWith(title: nil, message: String(format: "get entitlements to %@", entitlementsDir), style: .informational)
                            NSWorkspace.shared.open(URL(fileURLWithPath: entitlementsDir as String))
                        } else {
                            return
                        }
                    }
                }
                return
            } else {
                showAlertWith(title: nil, message: "Please select mobileprovision or IPA file", style: .critical)
            }
        }
    }

    @IBAction func actionBrowsEntitlements(_ sender: Any) {
        let openPanel = NSOpenPanel()
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.canCreateDirectories = false
        openPanel.canChooseFiles = true
        openPanel.allowedContentTypes = [.propertyList]
        openPanel.begin { (result) -> Void in
            if result == .OK {
                self.textFieldEntitlementsPath.stringValue = openPanel.url?.path ?? ""
            }
        }
    }

    @IBAction func actionBrowseProvisioning(_ sender: Any) {
        let openPanel = NSOpenPanel()
        openPanel.allowsMultipleSelection = false
        openPanel.canChooseDirectories = false
        openPanel.canCreateDirectories = false
        openPanel.canChooseFiles = true
        openPanel.allowedContentTypes = [UTType(filenameExtension: "mobileprovision") ?? .data]
        openPanel.begin { (result) -> Void in
            if result == .OK {
                self.textFieldProvisioningPath.stringValue = openPanel.url?.path ?? ""
            }
        }
    }

    @IBAction func actionChangeBundleId(_ sender: Any) {
        textFieldBundleId.isEnabled = buttonChangeBundleId.state == .on
    }

    @IBAction func actionSign(_ sender: Any) {
        let ipaPath = textFieldIpaPath.stringValue
        let provisioningPath = textFieldProvisioningPath.stringValue
        let entitlementsPath = textFieldEntitlementsPath.stringValue

        let bundleId: String? = buttonChangeBundleId.state == .on ? textFieldBundleId.stringValue : nil
        let displayedCertificate = comboBoxCertificates.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let certificateName = certificates.first(where: { $0.displayName == displayedCertificate })?.commonName
            ?? certificates.first(where: { $0.commonName == displayedCertificate })?.commonName

        if ipaPath.isEmpty {
            showAlertWith(title: nil, message: "IPA file not selected", style: .critical)
            return
        }

        guard let commonName = certificateName else {
            showAlertWith(title: nil, message: "Signing certificate not selected", style: .critical)
            return
        }

        // if let selectedCertificate = certificates.first(where: { $0.commonName == commonName }),
        //    selectedCertificate.status != "Valid" {
        //     showAlertWith(title: nil,
        //                   message: "Selected certificate is \(selectedCertificate.status.lowercased()).",
        //                   style: .critical)
        //     return
        // }

        tempDir = URL(fileURLWithPath: ipaPath).deletingLastPathComponent().path
        tempDir?.append("/tmp")
        if let path = tempDir {
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: nil)
        }

        if !entitlementsPath.isEmpty {
            if !FileManager.default.fileExists(atPath: entitlementsPath) {
                showAlertWith(title: nil,
                              message: "Entitlements not exists!",
                              style: .critical)
                return
            }
        }
        UserDefaults.standard.setValue(entitlementsPath, forKey: kEntitlementsPathKey)

        // if there is a path to provisioning profile, check right pair with signing certificate
        if !provisioningPath.isEmpty {
            guard let organizationUnit = organizationUnitFromCertificate(by: commonName) else {
                showAlertWith(title: nil,
                              message: "Can not retrieve organization unit value for certificate \(commonName)",
                              style: .critical)
                return
            }
            if !FileManager.default.fileExists(atPath: provisioningPath) {
                showAlertWith(title: nil,
                              message: "Provisioning not exists!",
                              style: .critical)
                return
            }
            guard let teamIdentifier = teamIdentifierFromProvisioning(path: provisioningPath) else {
                showAlertWith(title: nil,
                              message: "Can not retrieve team identifier from provisioning profile",
                              style: .critical)
                return
            }

            if organizationUnit.compare(teamIdentifier) != .orderedSame {
                showAlertWith(title: nil,
                              message: "There is a problem!\n" +
                                  "Different team identifiers\n" +
                                  "Provisioing team identifier: \(teamIdentifier)\n" +
                                  "Certificate team identifier: \(organizationUnit)\n" +
                                  "Check it and select the right pair.",
                              style: .critical)
                return
            }
        }

        UserDefaults.standard.setValue(provisioningPath, forKey: kLastProvisioningPathKey)
        if buttonChangeBundleId.state == .on {
            UserDefaults.standard.setValue(bundleId, forKey: kLastBundleIdKey)
        }
        UserDefaults.standard.setValue(commonName, forKey: kLastCertificateKey)
        let displayName = textFieldDisplayName.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = textFieldVersion.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let build = textFieldBuild.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        signIpaWith(path: ipaPath, developer: commonName, provisioning: provisioningPath, bundle: bundleId, entitlementsPath: entitlementsPath.isEmpty ? nil : entitlementsPath, displayName: displayName, version: version, build: build)
    }

    // MARK: - Alert

    private func showAlertWith(title: String?, message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.messageText = title ?? "XReSign"
        alert.informativeText = message
        alert.alertStyle = style
        alert.addButton(withTitle: "Close")
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }
}

// MARK: - NSComboBoxDelegate

extension ViewController: NSComboBoxDelegate {
    func comboBoxSelectionDidChange(_ notification: Notification) {
        if let comboBox = notification.object as? NSComboBox, comboBox === comboBoxKeychains {
            guard comboBox.indexOfSelectedItem < keychains.count else { return }
            loadCertificatesFromKeychain(Array(keychains.values)[comboBox.indexOfSelectedItem])
        }
    }
}

// MARK: - NSComboBoxDataSource

extension ViewController: NSComboBoxDataSource {
    func numberOfItems(in comboBox: NSComboBox) -> Int {
        if comboBox === comboBoxKeychains {
            return keychains.count
        } else if comboBox === comboBoxCertificates {
            return certificates.count
        }
        return 0
    }

    func comboBox(_ comboBox: NSComboBox, objectValueForItemAt index: Int) -> Any? {
        if comboBox === comboBoxKeychains {
            return Array(keychains.keys)[index]
        } else if comboBox === comboBoxCertificates {
            return certificates[index].displayName
        }
        return nil
    }
}
