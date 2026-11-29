import SwiftUI

// MARK: home

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var fieldFocused: Bool

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEEE d MMMM"
        return f
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 6) {
                        Dot(filled: false, size: 10).padding(.bottom, 22)
                        Text(Self.clock.string(from: context.date))
                            .font(.system(size: 64, weight: .thin))
                            .monospacedDigit()
                            .foregroundStyle(Theme.fg)
                        Text(Self.day.string(from: context.date))
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.dim)
                    }
                }
                .padding(.top, 36)

                field.padding(.top, 34)
                engines.padding(.top, 12)

                Group {
                    if model.checking {
                        Text("Checking...").font(Theme.mono(12)).foregroundStyle(Theme.dim)
                    } else if let problem = model.setupProblem {
                        Text(problem).font(.system(size: 13)).foregroundStyle(Theme.faint)
                    } else if let note = model.note {
                        Text(note).font(.system(size: 13)).foregroundStyle(Theme.faint)
                    }
                }
                .padding(.top, 14)

                recent.padding(.top, 30)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { fieldFocused = true }
        .onChange(of: model.focusField) { _, _ in fieldFocused = true }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: model.engine == .youtube ? "play.rectangle" : "magnifyingglass")
                .font(.system(size: 15))
                .foregroundStyle(Theme.faint)
            TextField("", text: $model.text,
                      prompt: Text(model.engine == .youtube ? "Search YouTube for what you need" : "Search for what you need")
                          .foregroundStyle(Theme.faint))
                .focused($fieldFocused)
                .submitLabel(.search)
                .onSubmit { model.submit() }
                .textInputAutocapitalization(.never)
                .font(.system(size: 17))
                .foregroundStyle(Theme.fg)
            if !model.text.isEmpty {
                Button {
                    model.text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.faint)
                }
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 14)
        .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private var engines: some View {
        HStack(spacing: 2) {
            segment("Web", .web)
            segment("YouTube", .youtube)
        }
        .padding(3)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func segment(_ title: String, _ engine: Engine) -> some View {
        Button {
            model.engine = engine
            fieldFocused = true
        } label: {
            Text(title)
                .font(Theme.mono(12, .medium))
                .foregroundStyle(model.engine == engine ? Theme.fg : Theme.faint)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(model.engine == engine ? Theme.field : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var recent: some View {
        if !model.recent.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("RECENT")
                    .font(Theme.mono(11, .medium))
                    .foregroundStyle(Theme.faint)
                    .padding(.bottom, 8)
                ForEach(model.recent) { r in
                    Button {
                        model.use(r)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: r.youtube ? "play.rectangle" : "magnifyingglass")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.faint)
                                .frame(width: 18)
                            Text(r.query)
                                .font(.system(size: 15))
                                .foregroundStyle(Theme.dim)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
                    .contextMenu {
                        Button(role: .destructive) { model.forget(r) } label: { Label("Remove", systemImage: "trash") }
                    }
                }
            }
        }
    }
}

// MARK: something was stopped

struct BlockedView: View {
    @EnvironmentObject private var model: AppModel
    let block: Block

    @State private var explaining = false
    @State private var because = ""
    @State private var asking = false
    @State private var answer: String?
    @State private var refusedAt: Date?
    @State private var unreachable = false
    @FocusState private var becauseFocused: Bool

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Dot(filled: true, size: 12).padding(.bottom, 26)
                    Text(block.headline)
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(Theme.fg)
                    Text(block.reason)
                        .font(.system(size: 17))
                        .foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 12)
                    if !block.subject.isEmpty {
                        Text(block.subject)
                            .font(Theme.mono(13))
                            .foregroundStyle(Theme.faint)
                            .lineLimit(3)
                            .padding(.top, 18)
                    }
                    if explaining { explainBox.padding(.top, 34) }
                }
                .padding(.horizontal, 24)
                .padding(.top, 110)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button(block.kind == .search ? "Search something else" : "Back") { model.dismissBlock() }
                    .buttonStyle(PrimaryButton())
                if block.canExplain && !explaining {
                    Button("It is for work") {
                        explaining = true
                        becauseFocused = true
                    }
                    .buttonStyle(QuietButton())
                }
                openAnyway
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(Theme.bg)
        }
    }

    private var explainBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What do you need it for?")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.dim)
            TextField("", text: $because, axis: .vertical)
                .lineLimit(2...5)
                .focused($becauseFocused)
                .font(.system(size: 16))
                .foregroundStyle(Theme.fg)
                .padding(12)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            if let answer {
                Text(answer)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(asking ? "Asking..." : "Ask again") {
                Task { await ask() }
            }
            .buttonStyle(QuietButton())
            .disabled(asking || because.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    /// After a refusal: a full minute first, as in the extension. At once when the AI is down.
    @ViewBuilder private var openAnyway: some View {
        if block.canExplain, refusedAt != nil || unreachable {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = unreachable ? 0 : max(0, 60 - Int(context.date.timeIntervalSince(refusedAt ?? context.date)))
                Button(left > 0 ? "Open anyway in \(left) s" : "Open anyway") { model.openAnyway(block) }
                    .buttonStyle(QuietButton())
                    .disabled(left > 0)
                    .opacity(left > 0 ? 0.5 : 1)
            }
            .frame(height: 50)
        }
    }

    private func ask() async {
        asking = true
        let outcome = await Judge.shared.explain(block, because: because)
        asking = false
        if outcome.accepted {
            model.openAnyway(block)
            return
        }
        answer = outcome.reason
        if outcome.unreachable {
            unreachable = true
        } else if !outcome.tooShort, refusedAt == nil {
            refusedAt = Date()
        }
    }
}

// MARK: a page

struct BrowserScreen: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var browser = Browser.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button {
                    browser.back()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 42, height: 42)
                }
                .accessibilityLabel("Back")
                Button {
                    model.editSearch()
                } label: {
                    HStack(spacing: 9) {
                        Dot(filled: false, size: 7)
                        Text(browser.label)
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.fg)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                Button {
                    model.goHome()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 42, height: 42)
                }
                .accessibilityLabel("Close")
            }
            .foregroundStyle(Theme.dim)
            .padding(.horizontal, 6)
            .padding(.bottom, 6)

            ZStack(alignment: .top) {
                WebViewHost().ignoresSafeArea(edges: .bottom)
                if browser.loading {
                    GeometryReader { g in
                        Rectangle()
                            .fill(Theme.fg.opacity(0.7))
                            .frame(width: g.size.width * max(0.08, browser.progress), height: 2)
                    }
                    .frame(height: 2)
                    .allowsHitTesting(false)
                }
                if model.checking {
                    Text("Checking...")
                        .font(Theme.mono(12))
                        .foregroundStyle(Theme.fg)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Theme.raise, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.line2, lineWidth: 1))
                        .padding(.top, 14)
                }
            }
        }
        .background(Theme.bg)
    }
}
