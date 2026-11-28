#!/usr/bin/env swift
import Contacts
import Foundation

let outputPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Rime/contacts_private.tsv")
let tempPath = outputPath + ".tmp"

func toPinyinSyllables(_ text: String) -> (full: String, initials: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return ("", "") }

    // If pure ASCII letters/spaces, normalize directly
    let mutable = NSMutableString(string: trimmed) as CFMutableString
    CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
    CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
    let latin = (mutable as String).lowercased()

    // Split into letter-only tokens to build full pinyin and initials
    var fullParts: [String] = []
    var initialChars: [Character] = []
    var current = ""

    for ch in latin {
        if ch >= "a" && ch <= "z" {
            current.append(ch)
        } else {
            if !current.isEmpty {
                fullParts.append(current)
                if let first = current.first {
                    initialChars.append(first)
                }
                current = ""
            }
        }
    }
    if !current.isEmpty {
        fullParts.append(current)
        if let first = current.first {
            initialChars.append(first)
        }
    }

    return (fullParts.joined(), String(initialChars))
}

func cleanPhoneNumber(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    var result = ""
    for (idx, ch) in s.enumerated() {
        if ch >= "0" && ch <= "9" {
            result.append(ch)
        } else if ch == "+" && idx == 0 {
            result.append(ch)
        }
    }
    // Strip +86 prefix for Chinese mainland 11-digit mobile numbers
    if result.hasPrefix("+86") {
        let rest = String(result.dropFirst(3))
        if rest.count == 11 && rest.hasPrefix("1") {
            return rest
        }
    }
    s = result
    return s
}

func sanitizeField(_ s: String) -> String {
    return s
        .replacingOccurrences(of: "\t", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

let store = CNContactStore()
let semaphore = DispatchSemaphore(value: 0)
var granted = false
var authError: Error?

let status = CNContactStore.authorizationStatus(for: .contacts)
if status == .authorized {
    granted = true
} else if status == .notDetermined {
    store.requestAccess(for: .contacts) { ok, err in
        granted = ok
        authError = err
        semaphore.signal()
    }
    semaphore.wait()
} else {
    fputs("ERROR: 未获得 macOS「通讯录」访问权限（当前状态：\(status.rawValue)）。请在 系统设置 -> 隐私与安全性 -> 通讯录 中允许当前终端/应用访问，然后重试。\n", stderr)
    exit(2)
}

if !granted {
    fputs("ERROR: 通讯录授权被拒绝或失败：\(authError?.localizedDescription ?? "unknown")\n", stderr)
    exit(2)
}

let keys: [CNKeyDescriptor] = [
    CNContactFamilyNameKey as CNKeyDescriptor,
    CNContactGivenNameKey as CNKeyDescriptor,
    CNContactMiddleNameKey as CNKeyDescriptor,
    CNContactNicknameKey as CNKeyDescriptor,
    CNContactOrganizationNameKey as CNKeyDescriptor,
    CNContactPhoneNumbersKey as CNKeyDescriptor,
    CNContactFormatter.descriptorForRequiredKeys(for: .fullName)
]

let request = CNContactFetchRequest(keysToFetch: keys)
var lines: [String] = []
var seenNames = Set<String>()
var seenPhones = Set<String>()
var contactCount = 0
var nameCount = 0
var phoneCount = 0

do {
    try store.enumerateContacts(with: request) { contact, _ in
        contactCount += 1
        var displayName = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
        displayName = sanitizeField(displayName)
        if displayName.isEmpty {
            displayName = sanitizeField(contact.nickname)
        }
        if displayName.isEmpty {
            displayName = sanitizeField(contact.organizationName)
        }
        guard !displayName.isEmpty else { return }

        // Remove internal spaces between CJK characters (CNContactFormatter sometimes adds space)
        let compactName: String
        if displayName.range(of: "\\p{Han}", options: .regularExpression) != nil {
            compactName = displayName.replacingOccurrences(of: " ", with: "")
        } else {
            compactName = displayName
        }

        let py = toPinyinSyllables(compactName)
        guard !py.full.isEmpty else { return }

        // Record name entry (prefer >= 2 letters to avoid single-char noise)
        if py.full.count >= 2 {
            let nameKey = "\(compactName)\t\(py.full)"
            if !seenNames.contains(nameKey) {
                seenNames.insert(nameKey)
                lines.append("N\t\(compactName)\t\(py.full)\t\(py.initials)")
                nameCount += 1
            }
        }

        // Also record nickname if distinct
        let nick = sanitizeField(contact.nickname)
        var nickPy = (full: "", initials: "")
        if !nick.isEmpty && nick != compactName {
            nickPy = toPinyinSyllables(nick)
            if nickPy.full.count >= 2 {
                let nickKey = "\(nick)\t\(nickPy.full)"
                if !seenNames.contains(nickKey) {
                    seenNames.insert(nickKey)
                    lines.append("N\t\(nick)\t\(nickPy.full)\t\(nickPy.initials)")
                    nameCount += 1
                }
            }
        }

        // Record phone numbers
        var contactPhones: [(phone: String, label: String)] = []
        var localSeen = Set<String>()
        for labeled in contact.phoneNumbers {
            let num = cleanPhoneNumber(labeled.value.stringValue)
            guard num.count >= 3, !localSeen.contains(num) else { continue }
            localSeen.insert(num)
            let rawLabel = labeled.label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
            contactPhones.append((num, sanitizeField(rawLabel)))
        }

        let multi = contactPhones.count > 1
        for item in contactPhones {
            let label = multi ? item.label : ""
            let phoneKey = "\(compactName)\t\(item.phone)"
            if !seenPhones.contains(phoneKey) {
                seenPhones.insert(phoneKey)
                lines.append("P\t\(compactName)\t\(py.full)\t\(py.initials)\t\(item.phone)\t\(label)")
                phoneCount += 1
            }
            if !nick.isEmpty && !nickPy.full.isEmpty && nick != compactName {
                let nickPhoneKey = "\(nick)\t\(item.phone)"
                if !seenPhones.contains(nickPhoneKey) {
                    seenPhones.insert(nickPhoneKey)
                    lines.append("P\t\(nick)\t\(nickPy.full)\t\(nickPy.initials)\t\(item.phone)\t\(label)")
                }
            }
        }
    }
} catch {
    fputs("ERROR: 读取通讯录失败：\(error.localizedDescription)\n", stderr)
    exit(1)
}

let content = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
do {
    try content.write(toFile: tempPath, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempPath)
    if FileManager.default.fileExists(atPath: outputPath) {
        try FileManager.default.removeItem(atPath: outputPath)
    }
    try FileManager.default.moveItem(atPath: tempPath, toPath: outputPath)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outputPath)
} catch {
    fputs("ERROR: 写入 \(outputPath) 失败：\(error.localizedDescription)\n", stderr)
    exit(1)
}

print("SYNC_OK: 扫描 \(contactCount) 位联系人 -> 同步 \(nameCount) 条姓名、\(phoneCount) 条电话号码（文件权限 600）。")

// Trigger Squirrel reload if installed
let squirrelPath = "/Library/Input Methods/Squirrel.app/Contents/MacOS/Squirrel"
if FileManager.default.isExecutableFile(atPath: squirrelPath) {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: squirrelPath)
    task.arguments = ["--reload"]
    try? task.run()
    task.waitUntilExit()
    print("SQUIRREL_RELOADED")
}
