import SwiftUI
import AppKit
import Combine

// MARK: - Presets

struct ProfileIconPreset: Identifiable, Equatable {
    let symbol: String
    let label: String
    var id: String { symbol }

    static let all: [ProfileIconPreset] = [
        .init(symbol: "person.fill", label: "Person"),
        .init(symbol: "star.fill", label: "Star"),
        .init(symbol: "bolt.fill", label: "Bolt"),
        .init(symbol: "heart.fill", label: "Heart"),
        .init(symbol: "flame.fill", label: "Flame"),
        .init(symbol: "leaf.fill", label: "Leaf"),
        .init(symbol: "moon.stars.fill", label: "Night"),
        .init(symbol: "sun.max.fill", label: "Sun"),
        .init(symbol: "pawprint.fill", label: "Paw"),
        .init(symbol: "gamecontroller.fill", label: "Games"),
        .init(symbol: "music.note", label: "Music"),
        .init(symbol: "sparkles", label: "Sparkles"),
        .init(symbol: "cloud.fill", label: "Cloud"),
        .init(symbol: "camera.fill", label: "Camera")
    ]
}

// MARK: - ProfileIconStore

/// Persists the profile button's icon. Users can choose a built-in symbol or
/// import their own picture from the Photos library or Finder; custom images
/// are aspect-filled into a 256×256 PNG in Application Support so they survive
/// relaunches and are never modified in place.
@MainActor
final class ProfileIconStore: ObservableObject {
    static let shared = ProfileIconStore()
    static let defaultSymbol = "person.fill"

    @Published private(set) var presetSymbol: String
    @Published private(set) var usesCustomImage: Bool
    @Published private(set) var customImage: NSImage?
    @Published private(set) var customImageName: String?

    private enum Keys {
        static let symbol = "browser.profile.presetSymbol"
        static let usesCustom = "browser.profile.usesCustomImage"
        static let imageName = "browser.profile.customImageName"
    }

    private let customImageURL: URL?

    private init() {
        let defaults = UserDefaults.standard
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("North", isDirectory: true)
        if let directory {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        customImageURL = directory?.appendingPathComponent("profile-icon.png")

        let savedSymbol = defaults.string(forKey: Keys.symbol) ?? Self.defaultSymbol
        presetSymbol = ProfileIconPreset.all.contains(where: { $0.symbol == savedSymbol }) ? savedSymbol : Self.defaultSymbol

        var loadedImage: NSImage?
        if let customImageURL {
            loadedImage = NSImage(contentsOf: customImageURL)
        }
        customImage = loadedImage
        customImageName = defaults.string(forKey: Keys.imageName)
        usesCustomImage = (defaults.object(forKey: Keys.usesCustom) as? Bool ?? false) && loadedImage != nil
    }

    func selectPreset(_ symbol: String) {
        guard ProfileIconPreset.all.contains(where: { $0.symbol == symbol }) else { return }
        presetSymbol = symbol
        usesCustomImage = false
        persist()
    }

    /// Stores a custom picture (from Photos or Finder) as the profile icon.
    @discardableResult
    func setCustomImage(_ image: NSImage, name: String?) -> Bool {
        let normalized = Self.squareImage(from: image, side: 256) ?? image
        var saved = false
        if let customImageURL {
            if let data = Self.pngData(from: normalized) {
                do {
                    try data.write(to: customImageURL, options: .atomic)
                    saved = true
                } catch {
                    saved = false
                }
            }
        }
        customImage = normalized
        customImageName = name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? name : "Custom picture"
        usesCustomImage = true
        persist()
        return saved
    }

    func removeCustomImage() {
        if let customImageURL {
            try? FileManager.default.removeItem(at: customImageURL)
        }
        customImage = nil
        customImageName = nil
        usesCustomImage = false
        persist()
    }

    func resetToDefault() {
        removeCustomImage()
        presetSymbol = Self.defaultSymbol
        persist()
    }

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(presetSymbol, forKey: Keys.symbol)
        defaults.set(usesCustomImage, forKey: Keys.usesCustom)
        if let customImageName {
            defaults.set(customImageName, forKey: Keys.imageName)
        } else {
            defaults.removeObject(forKey: Keys.imageName)
        }
    }

    // MARK: Image helpers

    private static func squareImage(from image: NSImage, side: CGFloat) -> NSImage? {
        let sourceSize = image.size
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let target = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let scale = max(rect.width / sourceSize.width, rect.height / sourceSize.height)
            let drawSize = NSSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
            let drawRect = NSRect(
                x: rect.midX - drawSize.width / 2,
                y: rect.midY - drawSize.height / 2,
                width: drawSize.width,
                height: drawSize.height
            )
            NSGraphicsContext.current?.imageInterpolation = .high
            image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return target
    }

    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
