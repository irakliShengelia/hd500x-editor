import AppKit
import HD500XKit
import SwiftUI

/// Line 6's drawing of the amp, cab or pedal a block's model is based on. The drawings are read
/// from the installed POD HD500X Edit when shown, never copied into this app.
struct ModelPicture: View {
    @Environment(PedalStore.self) private var store
    let block: Block

    var body: some View {
        if let image = ModelPictureCache.image(of: block.modelType, in: store.catalog) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .accessibilityHidden(true)
        } else {
            Image(systemName: block.symbolName)
                .font(.title2)
                .foregroundStyle(block.tint.opacity(0.6))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }
}

@MainActor
private enum ModelPictureCache {
    private static var images: [UInt32: NSImage] = [:]

    static func image(of model: UInt32, in catalog: ModelCatalog) -> NSImage? {
        if let image = images[model] { return image }
        guard let data = catalog.pictureData(ofModel: model), let image = NSImage(data: data) else { return nil }
        images[model] = image
        return image
    }
}

/// Line 6's drawing of one of the 8 mics, from the installed POD HD500X Edit.
struct MicPicture: View {
    @Environment(PedalStore.self) private var store
    let index: Int

    var body: some View {
        if let image = MicPictureCache.image(of: index, in: store.catalog) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "mic")
                .font(.title3)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

@MainActor
private enum MicPictureCache {
    private static var images: [Int: NSImage] = [:]

    static func image(of index: Int, in catalog: ModelCatalog) -> NSImage? {
        if let image = images[index] { return image }
        guard let data = catalog.micPictureData(index), let image = NSImage(data: data) else { return nil }
        images[index] = image
        return image
    }
}
