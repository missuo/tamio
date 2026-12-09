//
//  SidebarSlide.swift
//  Tamio (macOS)
//
//  Tracks whether the sidebar slide animation is active.
//

import AppKit
import Combine

@MainActor
final class SidebarSlide: ObservableObject {
    static let shared = SidebarSlide()

    @Published private(set) var sliding = false
    private var end: DispatchWorkItem?

    func begin() {
        if !sliding { sliding = true }
        end?.cancel()
        let finish = DispatchWorkItem { [weak self] in self?.sliding = false }
        end = finish
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: finish)
    }
}
