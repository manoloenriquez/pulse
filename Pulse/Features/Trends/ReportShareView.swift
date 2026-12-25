import OSLog
import PulseCore
import SwiftUI
import UIKit

/// Preview of the image, the choice of what goes into it, and the two ways to send it.
struct ReportShareView: View {
    let data: ReportData
    @Environment(\.services) private var services
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ShareItem.defaultSelection
    @State private var image: Rendered?

    private struct Rendered {
        let preview: UIImage
        let file: ReportImageFile
    }

    private var isDemo: Bool { services?.isDemo ?? false }
    private var content: ShareContent { ShareContent(data: data, selection: selection, formatter: formatter, isDemo: isDemo) }
    private var fileName: String { "pulse-\(data.period.rawValue)-\(data.range.first)\(isDemo ? "-demo" : "")" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.xl) {
                    preview
                    choices
                    actions
                }
                .padding(Space.l)
            }
            .screenBackground()
            .navigationTitle("Share report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .task(id: selection) { render() }
    }

    @ViewBuilder private var preview: some View {
        if content.lines.isEmpty {
            Text("Choose at least one line to share.").font(.subheadline).foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 120)
        } else if let image {
            Image(uiImage: image.preview)
                .resizable().scaledToFit()
                .frame(maxWidth: 300)
                .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Palette.hairline) }
                .accessibilityLabel("Preview: " + content.lines.map { "\($0.title) \($0.value) \($0.unit)" }.joined(separator: ", "))
        } else {
            LoadingState()
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader("Include", subtitle: "No name, birth date, location or journal answers")
            VStack(spacing: 0) {
                let items = ShareContent.available(data)
                ForEach(items) { item in
                    if item != items.first { Divider().overlay(Palette.hairline) }
                    Toggle(item.title, isOn: Binding(get: { selection.contains(item) }, set: { isOn in
                        if isOn { selection.insert(item) } else { selection.remove(item) }
                    }))
                    .frame(minHeight: 44)
                    .padding(.vertical, Space.xs)
                    .accessibilityIdentifier("report.include.\(item.rawValue)")
                }
            }
            .padding(.horizontal, Space.l)
            .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
        }
    }

    @ViewBuilder private var actions: some View {
        if !content.lines.isEmpty {
            VStack(spacing: Space.m) {
                if let file = image?.file, let preview = image?.preview {
                    ShareLink(item: file, preview: SharePreview(content.heading, image: Image(uiImage: preview))) {
                        Label("Share image", systemImage: "photo").font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("report.shareImage")
                }
                ShareLink(item: csv, preview: SharePreview("\(fileName).csv")) {
                    Label("Share numbers as CSV", systemImage: "tablecells")
                }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("report.shareCSV")
            }
        }
    }

    private var csv: ReportCSVFile {
        let chosen = selection.intersection(ShareContent.available(data))
        return ReportCSVFile(text: ReportCSV.make(days: data.elapsedDays, values: data.values, selection: chosen,
                                                  hrv: data.hrv, isDemo: isDemo), name: fileName)
    }

    private func render() {
        let content = content
        guard !content.lines.isEmpty else { return image = nil }
        let renderer = ImageRenderer(content: ReportShareCard(content: content)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, .large))
        renderer.scale = 3
        renderer.isOpaque = true
        // Palette colours resolve against the trait collection, not only the SwiftUI environment.
        var rendered: UIImage?
        UITraitCollection(userInterfaceStyle: .dark).performAsCurrent { rendered = renderer.uiImage }
        guard let rendered, let png = rendered.pngData() else {
            Logger(subsystem: "Pulse", category: "report").error("The report image could not be rendered")
            return image = nil
        }
        image = Rendered(preview: rendered, file: ReportImageFile(png: png, name: fileName))
    }
}
