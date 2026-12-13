import HD500XKit
import SwiftUI

/// The model name in the inspector. Clicking it (or ⇧⌘M) opens a searchable list of the models
/// the block can hold.
struct ModelMenu: View {
    @Environment(PedalStore.self) private var store
    let block: Block

    var body: some View {
        if store.showsControls, !ModelPicker.groups(for: block, in: store.catalog).isEmpty {
            @Bindable var store = store
            Button {
                store.isPickingModel = true
            } label: {
                HStack(spacing: 4) {
                    Text(block.modelName(store.catalog)).font(.title3)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!store.canEdit)
            .help("Change the model (⇧⌘M). Its knobs go to the new model's defaults.")
            .accessibilityLabel("Model: \(block.modelName(store.catalog))")
            .accessibilityHint("Opens a list of models to choose from")
            .popover(isPresented: $store.isPickingModel, arrowEdge: .bottom) {
                ModelPicker(block: block) { store.isPickingModel = false }
            }
        } else {
            Text(block.modelName(store.catalog))
                .font(.title3)
                .textSelection(.enabled)
        }
    }
}

/// Type to narrow the list (by model or category name), arrows to move, Return to choose.
struct ModelPicker: View {
    typealias Model = (type: UInt32, name: String)
    typealias Group = (title: String, models: [Model])

    @Environment(PedalStore.self) private var store
    let block: Block
    let close: () -> Void
    @State private var search = ""
    @State private var highlighted: UInt32?
    @FocusState private var searchFocused: Bool

    private var groups: [Group] { Self.groups(for: block, in: store.catalog) }

    private var shown: [Group] {
        let words = search.split(separator: " ").map(String.init)
        guard !words.isEmpty else { return groups }
        return groups.compactMap { group in
            let models = group.models.filter { model in
                words.allSatisfy { model.name.localizedStandardContains($0) || group.title.localizedStandardContains($0) }
            }
            return models.isEmpty ? nil : (group.title, models)
        }
    }

    private var order: [UInt32] { shown.flatMap { $0.models.map(\.type) } }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search \(groups.reduce(0) { $0 + $1.models.count }) models", text: $search)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onKeyPress(.escape) { close(); return .handled }
                .onSubmit { if let choice = highlighted ?? order.first { choose(choice) } }
                .padding(10)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                        ForEach(shown, id: \.title) { group in
                            Section {
                                ForEach(group.models, id: \.type) { model in
                                    row(model).id(model.type)
                                }
                            } header: {
                                if groups.count > 1 {
                                    Text(group.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 4)
                                        .background(.bar)
                                }
                            }
                        }
                        if shown.isEmpty {
                            Text("No model matches “\(search)”.")
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 24)
                        }
                    }
                    .padding(.bottom, 6)
                }
                .onAppear {
                    highlighted = block.modelType
                    proxy.scrollTo(block.modelType, anchor: .center)
                }
                .onChange(of: highlighted) { _, new in
                    if let new { proxy.scrollTo(new) }
                }
            }
            Divider()
            Text("The knobs go to the new model's defaults. ⌘Z undoes.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
        .frame(width: 320, height: 420)
        .onAppear { searchFocused = true }
        .onChange(of: search) {
            // Keep the highlight on something still shown.
            if let highlighted, order.contains(highlighted) { return }
            highlighted = order.first
        }
    }

    private func row(_ model: Model) -> some View {
        let isCurrent = model.type == block.modelType
        let isHighlighted = model.type == highlighted
        return Button {
            choose(model.type)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .opacity(isCurrent ? 1 : 0)
                Text(model.name)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .foregroundStyle(isHighlighted ? Color.white : Color.primary)
            .background(isHighlighted ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { if $0 { highlighted = model.type } }
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func move(_ step: Int) {
        let order = self.order
        guard !order.isEmpty else { return }
        guard let highlighted, let i = order.firstIndex(of: highlighted) else {
            self.highlighted = step > 0 ? order.first : order.last
            return
        }
        self.highlighted = order[min(max(i + step, 0), order.count - 1)]
    }

    private func choose(_ type: UInt32) {
        close()
        // Choosing the model it already has would only put its knobs back to the defaults.
        if type != block.modelType { store.setModel(block.slot, modelType: type) }
    }

    /// The models a block can hold, by kind: amps and preamps, cabs, or effect categories.
    static func groups(for block: Block, in catalog: ModelCatalog) -> [Group] {
        func named(_ types: [UInt32]) -> [Model] {
            types.compactMap { t in catalog.name(ofModel: t).map { (t, $0) } }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let types = catalog.modelTypes
        if block.isAmp {
            let amps = named(types.filter { $0 >> 16 == 0x0007 })
            return [("Amps", amps.filter { !$0.name.hasSuffix(" Pre") }),
                    ("Preamps", amps.filter { $0.name.hasSuffix(" Pre") })].filter { !$0.models.isEmpty }
        }
        if block.isCab {
            return [("Cabs", named(types.filter { $0 >> 16 == 0x0107 && $0 != 0x0107_FFFF }))].filter { !$0.models.isEmpty }
        }
        return FXCategory.allCases.map { category in
            (category.name, named(types.filter { FXCategory(modelType: $0) == category }))
        }.filter { !$0.models.isEmpty }
    }
}
