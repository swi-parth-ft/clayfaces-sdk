import SwiftUI
import ImageIO

struct StudioControls: View {
    let catalog: StudioCatalog
    let category: String
    @Binding var look: StudioLook
    @Binding var pose: String
    @State private var search = ""

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                if category == "Skin" {
                    Text("Skin tone").font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 32, maximum: 40))], alignment: .leading, spacing: 3) {
                        ForEach(catalog.palette.skinNames.indices, id: \.self) { i in
                            StudioSwatch(name: catalog.palette.skinNames[i], rgb: catalog.palette.skinRGB(i, shade: 0), selected: look.skin == i) { look.skin = i }
                        }
                    }
                    LabeledContent("Skin shade") { Slider(value: $look.shade, in: -1...1).accessibilityLabel("Skin shade") }
                }
                ForEach(catalog.fields.filter { $0.category == category && visible($0) }) { field in
                    VStack(alignment: .leading, spacing: 8) {
                        let title = field.name == "Style" || field.name == "Shape" ? field.section : field.section + " · " + field.name
                        let value = Binding<Double>(get: { look.values[field.id] ?? field.initial }, set: { new in
                            look.values[field.id] = new
                            if field.section == "Tongue piercings" { pose = "Tongue out" }
                            if field.section == "Teeth" { pose = "Grin" }
                        })
                        switch field.kind {
                        case "Bool":
                            Toggle(title, isOn: Binding(get: { value.wrappedValue != 0 }, set: { value.wrappedValue = $0 ? 1 : 0 }))
                        case "Float":
                            LabeledContent(title) { Slider(value: value, in: -1...1).accessibilityLabel(title) }
                        default:
                            Text(title).font(.headline)
                            if let colors = catalog.palette.swatches[field.id] {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 32, maximum: 40))], alignment: .leading, spacing: 5) {
                                    ForEach(Array(field.options.enumerated()), id: \.element.value) { i, option in
                                        StudioSwatch(name: option.name, rgb: colors[i], selected: Int(value.wrappedValue) == option.value) {
                                            value.wrappedValue = Double(option.value)
                                        }
                                    }
                                }
                            } else if let start = field.tileStart {
                                if field.options.count > 40 {
                                    TextField("Find a style", text: $search).textFieldStyle(.roundedBorder)
                                }
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76, maximum: 102))], alignment: .leading, spacing: 8) {
                                    ForEach(Array(field.options.enumerated()).filter { field.options.count <= 40 || search.isEmpty || $0.element.name.localizedCaseInsensitiveContains(search) }, id: \.element.value) { index, item in
                                        Button { value.wrappedValue = Double(item.value) } label: {
                                            VStack(spacing: 2) {
                                                if let tile = StudioTiles.image(start + index) {
                                                    Image(decorative: tile, scale: 1).resizable().scaledToFit().frame(height: 55)
                                                }
                                                Text(item.name).font(.caption).multilineTextAlignment(.center)
                                                    #if os(iOS)
                                                    .fixedSize(horizontal: false, vertical: true)
                                                    #else
                                                    .lineLimit(2)
                                                    #endif
                                            }.padding(4).frame(maxWidth: .infinity, minHeight: 82)
                                            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
                                            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(Int(value.wrappedValue) == item.value ? Color.accentColor : .clear, lineWidth: 2) }
                                        }.buttonStyle(.plain).help(item.name).accessibilityLabel(item.name)
                                        .accessibilityAddTraits(Int(value.wrappedValue) == item.value ? .isSelected : [])
                                    }
                                }
                            } else {
                                Picker(title, selection: value) {
                                    ForEach(field.options, id: \.value) { Text($0.name).tag(Double($0.value)) }
                                }.pickerStyle(.segmented).labelsHidden()
                            }
                        }
                    }
                }
            }.padding(.horizontal, 20).padding(.vertical, 15)
        }
    }

    private func visible(_ field: StudioField) -> Bool {
        func selected(_ key: String) -> String? {
            guard let f = catalog.fields.first(where: { $0.id == key }) else { return nil }
            return f.options.first(where: { Double($0.value) == (look.values[key] ?? f.initial) })?.name
        }
        let n = field.name
        if n.hasPrefix("Right "), let f = catalog.fields.first(where: { $0.id == field.section + "/Match ears" }),
           (look.values[f.id] ?? f.initial) != 0 { return false }
        if n.hasPrefix("Highlight ") || n.hasPrefix("Secondary ") || n.hasPrefix("Second ") || n.hasPrefix("Third ") || n.hasPrefix("Lens ") {
            return !["One Color", "Frame Color"].contains(selected(field.section + "/Color mode") ?? "")
        }
        return true
    }
}

private struct StudioSwatch: View {
    let name: String
    let rgb: [Double]
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Circle().fill(Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2]))
                .overlay { Circle().strokeBorder(Color.primary.opacity(0.2)) }.padding(3)
                .overlay { Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2) }
                .frame(width: 29, height: 29)
        }.buttonStyle(.plain).accessibilityLabel(name).help(name).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private enum StudioTiles {
    static var pages: [Int: CGImage] = [:]
    static func image(_ index: Int) -> CGImage? {
        let page = index / 64
        if pages[page] == nil, let url = Bundle.module.url(forResource: "LumaOptions-\(page)", withExtension: "png"),
           let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            pages[page] = CGImageSourceCreateImageAtIndex(src, 0, nil)
        }
        return pages[page]?.cropping(to: CGRect(x: index % 8 * 100, y: index % 64 / 8 * 100, width: 100, height: 100))
    }
}
