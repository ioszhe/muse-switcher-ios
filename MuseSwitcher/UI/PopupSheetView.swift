import SwiftUI
import WebKit

struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView.removeFromSuperview()
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PopupSheetView: View {
    @ObservedObject var controller: PopupSessionController
    @State private var urlDraft = ""
    @FocusState private var isEditingURL: Bool
    var onCopyURL: (String) -> Void
    var onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text("隔离弹窗")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MuseColors.accentBlue)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(MuseColors.accentBlueSoft, in: Capsule())

                    Text(controller.accountLabel)
                        .font(.caption)
                        .foregroundStyle(MuseColors.textMuted)
                        .lineLimit(1)

                    Spacer()

                    if controller.controllerHasDirectMedia {
                        Button { controller.downloadCurrentMedia() } label: {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 15))
                        }
                    }

                    Button { onCopyURL(controller.currentURL) } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 14))
                    }
                    .disabled(controller.currentURL.isEmpty)

                    Button("关闭") { onClose() }
                        .font(.subheadline.weight(.medium))
                }

                HStack(spacing: 6) {
                    Button { if controller.webView.canGoBack { controller.webView.goBack() } } label: {
                        Image(systemName: "chevron.left")
                            .frame(width: 28, height: 28)
                    }
                    .disabled(!controller.canGoBack)

                    Button { if controller.webView.canGoForward { controller.webView.goForward() } } label: {
                        Image(systemName: "chevron.right")
                            .frame(width: 28, height: 28)
                    }
                    .disabled(!controller.canGoForward)

                    TextField("输入网址", text: $urlDraft)
                        .font(.system(size: 12))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 8))
                        .focused($isEditingURL)
                        .onSubmit {
                            isEditingURL = false
                            controller.navigate(urlDraft)
                        }

                    Button { controller.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 28, height: 28)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MuseColors.bgStart)

            if controller.isLoading && controller.progress > 0 && controller.progress < 1 {
                ProgressView(value: controller.progress)
                    .tint(MuseColors.accentBlue)
                    .scaleEffect(x: 1, y: 0.6, anchor: .center)
            }

            Divider()

            WebViewHost(webView: controller.webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { urlDraft = controller.currentURL }
        .onChange(of: controller.currentURL) { _, newValue in
            if !isEditingURL { urlDraft = newValue }
        }
    }
}
