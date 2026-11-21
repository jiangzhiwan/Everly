import QuickLook
import SwiftUI

/// QuickLook preview of one stored document, with system sharing of the file.
/// The URL comes from the validated media store; a missing file degrades to a
/// clear failure note instead of an empty preview.
struct DocumentPreviewSheet: View {
    let filename: String
    let loadURL: () async -> URL?
    let onClose: () -> Void

    @State private var fileURL: URL?
    @State private var failedToLoad = false

    var body: some View {
        NavigationStack {
            Group {
                if let fileURL {
                    QuickLookPreview(url: fileURL)
                        .ignoresSafeArea(edges: .bottom)
                } else if failedToLoad {
                    ContentUnavailableView(
                        "无法打开文件",
                        systemImage: "doc.exclamationmark",
                        description: Text("原文件可能已被清理，请重新发送后再试。")
                    )
                } else {
                    HStack {
                        Spacer()
                        EverlyProgressView()
                        Spacer()
                    }
                }
            }
            .navigationTitle(filename)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭", action: onClose)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let fileURL {
                        ShareLink(item: fileURL) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel(Text("分享文件"))
                    }
                }
            }
            .task {
                fileURL = await loadURL()
                failedToLoad = fileURL == nil
            }
        }
    }
}

private struct QuickLookPreview: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        context.coordinator.url = url
        controller.reloadData()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(url: url)
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL

        init(url: URL) {
            self.url = url
        }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
            1
        }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as QLPreviewItem
        }
    }
}
