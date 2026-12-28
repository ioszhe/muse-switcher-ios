import SwiftUI

struct BrowserView: View {
    @ObservedObject var session: IsolatedSession
    @State private var urlDraft = ""
    @FocusState private var isEditingURL: Bool

    var onBackToList: () -> Void
    var onCopyURL: (String) -> Void
    var onResetAccount: () -> Void
    var onRefreshQuota: () -> Void
    var onExportCookie: () -> Void
    var onPromoteBlank: () -> Void = {}
    var onChangeEmail: () -> Void = {}
    var onCloseSession: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Button(action: onBackToList) {
                        Image(systemName: "house")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(MuseColors.textPrimary)
                            .frame(width: 34, height: 34)
                    }

                    TextField("输入网址后前往", text: $urlDraft)
                        .font(.system(size: 12.5))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                        .focused($isEditingURL)
                        .onSubmit {
                            isEditingURL = false
                            session.navigate(urlDraft)
                        }

                    Button { session.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(MuseColors.textPrimary)
                            .frame(width: 32, height: 34)
                    }

                    Menu {
                        Button {
                            onCopyURL(session.currentURL)
                        } label: {
                            Label("复制当前链接", systemImage: "doc.on.doc")
                        }
                        Button {
                            session.downloadCurrentVideo()
                        } label: {
                            Label("保存当前视频", systemImage: "arrow.down.circle")
                        }
                        if session.isBlank {
                            Button(action: onPromoteBlank) {
                                Label("转为正式账号", systemImage: "person.badge.plus")
                            }
                        } else {
                            Button(action: onRefreshQuota) {
                                Label("刷额度", systemImage: "arrow.clockwise.circle")
                            }
                        }
                        Button(action: onExportCookie) {
                            Label("导出 Cookie", systemImage: "square.and.arrow.up")
                        }
                        if !session.isBlank {
                            Button(action: onChangeEmail) {
                                Label("修改邮箱", systemImage: "at")
                            }
                            Button(action: onResetAccount) {
                                Label("清空重登", systemImage: "arrow.counterclockwise")
                            }
                        }
                        Divider()
                        Button(role: .destructive, action: onCloseSession) {
                            Label("关闭此会话", systemImage: "xmark.circle")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 17))
                            .foregroundStyle(MuseColors.textPrimary)
                            .frame(width: 32, height: 34)
                    }
                }

                HStack(spacing: 8) {
                    Text(session.isBlank ? "空白隔离" : "隔离会话")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(session.isBlank ? MuseColors.statusAmber : MuseColors.accentBlue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(session.isBlank ? MuseColors.statusAmberSoft : MuseColors.accentBlueSoft, in: Capsule())

                    Text(session.accountLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(MuseColors.textMuted)
                        .lineLimit(1)

                    Spacer()

                    Button { session.goBack() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 26, height: 24)
                    }
                    .disabled(!session.canGoBack)

                    Button { session.goForward() } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 26, height: 24)
                    }
                    .disabled(!session.canGoForward)
                }
                .padding(.horizontal, 6)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(MuseColors.bgStart)

            if session.isLoading && session.progress > 0 && session.progress < 1 {
                ProgressView(value: session.progress)
                    .tint(MuseColors.accentBlue)
                    .scaleEffect(x: 1, y: 0.6, anchor: .center)
            }

            Divider()

            WebViewHost(webView: session.webView)
                .id(session.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { urlDraft = session.currentURL }
        .onChange(of: session.currentURL) { _, newValue in
            if !isEditingURL { urlDraft = newValue }
        }
    }
}
