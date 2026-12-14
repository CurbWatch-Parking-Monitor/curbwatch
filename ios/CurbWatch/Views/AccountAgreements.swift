import SwiftUI

enum AccountDocument: String, Identifiable {
    case privacy, terms
    var id: Self { self }
    var title: LocalizedStringKey { self == .privacy ? "Privacy Policy" : "Terms and Conditions" }
    var article: AccountDocuments.Article? {
        self == .privacy ? AccountDocuments.bundled?.privacy : AccountDocuments.bundled?.terms
    }
}

struct AgreementRow: View {
    let document: AccountDocument
    @Binding var accepted: Bool
    let read: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(reduceMotion ? .linear(duration: 0.1) : .spring(duration: 0.32, bounce: 0.24)) {
                    accepted.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(.secondary.opacity(0.55), lineWidth: 1.5)
                        RoundedRectangle(cornerRadius: 6)
                            .fill(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .opacity(accepted ? 1 : 0)
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .scaleEffect(accepted || reduceMotion ? 1 : 0.3)
                            .opacity(accepted ? 1 : 0)
                    }
                    .frame(width: 21, height: 21)
                    Text("I accept the").foregroundStyle(.secondary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(document == .privacy ? "I accept the Privacy Policy" : "I accept the Terms and Conditions")
            .accessibilityValue(accepted ? "Checked" : "Unchecked")
            .accessibilityIdentifier("account.\(document.rawValue).check")
            Text(document.title)
                .fontWeight(.medium)
                .foregroundStyle(.tint)
                .underline(color: .accentColor.opacity(0.45))
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: read)
                .accessibilityAddTraits(.isLink)
                .accessibilityAction { read() }
                .accessibilityHint("Opens the document without checking the box")
                .accessibilityIdentifier("account.\(document.rawValue).read")
        }
        .font(.subheadline)
        .sensoryFeedback(.selection, trigger: accepted)
    }
}

struct LegalReader: View {
    let document: AccountDocument
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            ArticleBody(document: document, path: $path, close: { dismiss() })
                .navigationDestination(for: String.self) { anchor in
                    ArticleBody(document: .privacy, anchor: anchor, path: $path, close: { dismiss() })
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

private struct ArticleBody: View {
    let document: AccountDocument
    var anchor = ""
    @Binding var path: [String]
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let article = document.article {
                    VStack(alignment: .leading, spacing: 16) {
                        Text(verbatim: article.title)
                            .font(.largeTitle.bold())
                            .fontDesign(.rounded)
                            .accessibilityAddTraits(.isHeader)
                        Text("Last updated \(article.date)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        ForEach(article.sections, id: \.title) { section in
                            if !section.title.isEmpty {
                                Text(verbatim: section.title)
                                    .font(.title3.bold())
                                    .padding(.top, 8)
                                    .accessibilityAddTraits(.isHeader)
                                    .id(section.anchor ?? section.title)
                            }
                            ForEach(section.paragraphs, id: \.self) { paragraph in
                                Text(LocalizedStringKey(paragraph))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: 600, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 36)
                } else {
                    ContentUnavailableView("Document unavailable", systemImage: "doc.text")
                }
            }
            .onAppear {
                if !anchor.isEmpty { proxy.scrollTo(anchor, anchor: .top) }
            }
            .environment(\.openURL, OpenURLAction { url in
                guard url.host == "curbwatch.io", url.path == "/privacy" || url.path == "/privacy/" else {
                    return .systemAction
                }
                let section = url.fragment ?? ""
                if document == .privacy {
                    withAnimation(reduceMotion ? nil : .smooth) { proxy.scrollTo(section, anchor: .top) }
                } else {
                    path.append(section)
                }
                return .handled
            })
        }
        .navigationTitle("CurbWatch")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Close", systemImage: "xmark", action: close)
                    .accessibilityIdentifier("legal.close")
            }
        }
    }
}
