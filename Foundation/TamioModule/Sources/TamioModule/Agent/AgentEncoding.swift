//
//  AgentEncoding.swift
//  TamioModule
//
//  The output encoding a server can be set to and how it resolves: the
//  Windows code page the wrap switches the console to with `chcp`, and the
//  NSStringEncoding the exec channel decodes the bytes with. "" (the default)
//  is UTF-8.
//

import Foundation

enum AgentEncoding {
    /// IANA name → Windows code page, for the `chcp` the `cmd` and
    /// `powershell` wraps switch the console to before the command runs.
    static let codePages: [String: Int] = [
        "utf-8": 65001,
        "gbk": 936,
        "gb18030": 54936,
        "big5": 950,
        "shift_jis": 932,
        "euc_kr": 949,
        "windows-1252": 1252,
    ]

    static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// The code page the console is switched to. "" and "utf-8" are 65001; a
    /// name with no known code page returns nil and the wrap leaves the
    /// console alone.
    static func codePage(_ name: String) -> Int? {
        let name = normalized(name)
        if name.isEmpty || name == "utf-8" || name == "utf8" { return 65001 }
        return codePages[name]
    }

    /// The NSStringEncoding raw value the exec channel decodes with; 0 is
    /// UTF-8, the default. Resolved through CoreFoundation's IANA table, so
    /// any name it knows works, not only the ones with a code page above.
    /// An unresolvable name resolves to 0 as well: CoreFoundation reports
    /// those with kCFStringEncodingInvalidId, not 0.
    static func stringEncoding(_ name: String) -> UInt {
        let name = normalized(name)
        guard !name.isEmpty else { return 0 }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != 0, cf != kCFStringEncodingInvalidId else { return 0 }
        let ns = CFStringConvertEncodingToNSStringEncoding(cf)
        return ns == 0 || ns == kCFStringEncodingInvalidId ? 0 : ns
    }
}
