//
//  FilePicker.swift
//  TamioMobile
//
//  Pure UIKit UIDocumentPickerViewController helper.
//

import UIKit
import UniformTypeIdentifiers

@MainActor
final class UIKitDocumentPicker: NSObject, UIDocumentPickerDelegate {
    private static var active: [ObjectIdentifier: UIKitDocumentPicker] = [:]
    private let onPicked: ([URL]) -> Void

    private init(onPicked: @escaping ([URL]) -> Void) {
        self.onPicked = onPicked
        super.init()
    }

    static func present(
        from presenter: UIViewController,
        types: [UTType] = [.item],
        allowMultiple: Bool = false,
        onPicked: @escaping ([URL]) -> Void
    ) {
        let helper = UIKitDocumentPicker(onPicked: onPicked)
        let key = ObjectIdentifier(helper)
        active[key] = helper

        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = helper
        picker.allowsMultipleSelection = allowMultiple
        presenter.present(picker, animated: true)
    }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        onPicked(urls)
        Self.active.removeValue(forKey: ObjectIdentifier(self))
    }

    func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        Self.active.removeValue(forKey: ObjectIdentifier(self))
    }
}
