import SwiftUI

/// Big tappable category buttons, used by the share sheet and the "add link" screen.
struct CategoryGrid: View {
    let categories: [ReelCategory]
    var selectedID: UUID?
    var onPick: (ReelCategory) -> Void
    var onNew: () -> Void

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 10)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(categories) { category in
                let selected = category.id == selectedID
                let tint = CategoryStyle.color(category.color)
                Button { onPick(category) } label: {
                    VStack(spacing: 8) {
                        CategoryBadge(icon: category.icon, color: tint, size: 38)
                        Text(category.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 88)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(selected ? tint.opacity(0.18) : Color(.secondarySystemBackground))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(selected ? tint : .clear, lineWidth: 2)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(category.name)
            }
            Button(action: onNew) {
                VStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 24, weight: .semibold))
                    Text("New").font(.subheadline.weight(.medium))
                }
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, minHeight: 88)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New category")
        }
    }
}

/// Name, color and icon form, used to add or edit a category.
struct CategoryEditor: View {
    var title: String
    @State var name: String
    @State var icon: String
    @State var color: String
    var onSave: (_ name: String, _ icon: String, _ color: String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(title: String, category: ReelCategory? = nil,
         onSave: @escaping (_ name: String, _ icon: String, _ color: String) -> Void) {
        self.title = title
        _name = State(initialValue: category?.name ?? "")
        _icon = State(initialValue: category?.icon ?? "folder.fill")
        _color = State(initialValue: category?.color ?? "blue")
        self.onSave = onSave
    }

    private let iconColumns = [GridItem(.adaptive(minimum: 44), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: 14) {
                        CategoryBadge(icon: icon, color: CategoryStyle.color(color), size: 56)
                        TextField("Category name", text: $name)
                            .font(.title3.weight(.semibold))
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Color").font(.headline)
                        LazyVGrid(columns: iconColumns, spacing: 10) {
                            ForEach(CategoryStyle.colors, id: \.key) { option in
                                Button { color = option.key } label: {
                                    Circle()
                                        .fill(option.color.gradient)
                                        .frame(width: 34, height: 34)
                                        .overlay {
                                            if color == option.key {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 14, weight: .bold))
                                                    .foregroundStyle(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(option.key)
                                .accessibilityAddTraits(color == option.key ? .isSelected : [])
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Icon").font(.headline)
                        LazyVGrid(columns: iconColumns, spacing: 10) {
                            ForEach(CategoryStyle.icons, id: \.self) { symbol in
                                let selected = icon == symbol
                                Button { icon = symbol } label: {
                                    Image(systemName: symbol)
                                        .font(.system(size: 19, weight: .medium))
                                        .frame(width: 44, height: 44)
                                        .foregroundStyle(selected ? .white : .primary)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(selected ? AnyShapeStyle(CategoryStyle.color(color).gradient)
                                                               : AnyShapeStyle(Color(.secondarySystemBackground)))
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(symbol)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }
                }
                .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(name.trimmingCharacters(in: .whitespacesAndNewlines), icon, color)
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
