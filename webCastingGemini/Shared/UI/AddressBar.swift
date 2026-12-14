import Combine
import SwiftUI

struct AddressBar: View {
    @ObservedObject var browser: BrowserViewModel
    @Binding var draft: String
    let focused: FocusState<Bool>.Binding
    let home: Bool
    let open: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: home ? "magnifyingglass" : "globe")
                .foregroundStyle(home ? LiquidTheme.accent : LiquidTheme.muted)
                .padding(.leading, home ? 17 : 9).padding(.trailing, 5)
            TextField("输入网址或搜索视频", text: $draft, prompt: Text("输入网址或搜索视频").foregroundColor(LiquidTheme.muted))
                .textFieldStyle(.plain).focused(focused)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.go).onSubmit { open(draft) }
                .onChange(of: focused.wrappedValue) { _, editing in
                    if editing {
                        UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil)
                    }
                }
            if home || focused.wrappedValue {
                if !draft.isEmpty && focused.wrappedValue {
                    IconButton("xmark.circle.fill", "清空输入") { draft = "" }
                        .foregroundStyle(LiquidTheme.muted)
                }
                Button { open(draft) } label: {
                    Image(systemName: "arrow.right").font(.body.bold())
                        .frame(width: home ? 40 : 32, height: home ? 40 : 32)
                        .background(LiquidTheme.purple, in: Circle()).frame(width: 44, height: 44)
                }.buttonStyle(.plain).accessibilityLabel("前往").padding(.trailing, home ? 6 : 1)
            } else {
                IconButton(browser.isLoading ? "xmark" : "arrow.clockwise", browser.isLoading ? "停止加载" : "重新加载") {
                    if browser.isLoading { browser.actionSubject.send(.stop) } else { browser.reload() }
                }
            }
        }
        .frame(minHeight: home ? 60 : 44)
        .background(home ? LiquidTheme.surface : LiquidTheme.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(focused.wrappedValue ? LiquidTheme.accent : LiquidTheme.stroke))
        .shadow(color: .black.opacity(home ? 0.22 : 0), radius: 16, y: 7)
    }
}
