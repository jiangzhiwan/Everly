import EverlyKit
import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Storage module

struct StorageView: View {
    @EnvironmentObject private var model: AppModel

    @State private var buckets: [ServiceRoleClient.Bucket] = []
    @State private var selectedBucket: ServiceRoleClient.Bucket?
    @State private var objects: [ServiceRoleClient.StorageObject] = []
    @State private var currentPrefix = ""
    @State private var isLoadingBuckets = false
    @State private var isLoadingObjects = false
    @State private var newBucketName = ""
    @State private var newBucketPublic = false
    @State private var deletingObject: ServiceRoleClient.StorageObject?
    @State private var deletingBucket: ServiceRoleClient.Bucket?

    var body: some View {
        HSplitView {
            bucketPane
                .frame(minWidth: 260, maxWidth: 340, maxHeight: .infinity)
            objectPane
                .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("存储")
        .task { await loadBuckets() }
        .sheet(item: $deletingObject) { object in
            deleteObjectConfirm(object)
        }
        .sheet(item: $deletingBucket) { bucket in
            TypedConfirmSheet(
                title: "删除 Bucket",
                message: "将删除 bucket「\(bucket.name)」及其内部全部对象。此操作不可恢复。",
                requiredText: bucket.name,
                confirmLabel: "永久删除",
                onConfirm: {
                    deletingBucket = nil
                    Task { await deleteBucket(bucket) }
                },
                onCancel: { deletingBucket = nil })
        }
    }

    // MARK: Bucket pane

    private var bucketPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Buckets（\(buckets.count)）").font(.headline)
                Spacer()
                Button {
                    Task { await loadBuckets() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoadingBuckets)
            }
            if isLoadingBuckets {
                LoadingIndicator()
            } else if buckets.isEmpty {
                EmptyStateView(text: "没有 bucket")
            } else {
                List(buckets, selection: $selectedBucket) { bucket in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Image(systemName: bucket.isPublic == true ? "building.2" : "lock")
                                .foregroundStyle(bucket.isPublic == true ? Color.orange : Color.secondary)
                            Text(bucket.name).font(.callout.weight(.medium))
                        }
                        if bucket.isPublic == true {
                            Text("公开").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .tag(bucket)
                }
                .listStyle(.inset)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("新建 Bucket").font(.callout.weight(.medium))
                EverlyTextField(placeholder: "名称", text: $newBucketName)
                Toggle("公开访问", isOn: $newBucketPublic)
                HStack {
                    Button("创建") { Task { await createBucket() } }
                        .disabled(newBucketName.isEmpty)
                    if let selected = selectedBucket {
                        Button("删除当前 Bucket", role: .destructive) { deletingBucket = selected }
                            .font(.callout)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .padding(.top, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: selectedBucket) { _ in
            currentPrefix = ""
            Task { await loadObjects() }
        }
    }

    // MARK: Object pane

    private var objectPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label(
                    "\(selectedBucket?.name ?? "未选择 bucket")\(currentPrefix.isEmpty ? "/" : "/\(currentPrefix)")",
                    systemImage: "folder")
                    .font(.headline)
                Spacer()
                Button("上传文件…") { uploadPanel() }
                    .disabled(selectedBucket == nil)
                Button("刷新") { Task { await loadObjects() } }
                    .disabled(isLoadingObjects)
            }
            if currentPrefix.isEmpty {
                EmptyView()
            } else {
                Button("← 上一级") { goUp() }
                    .font(.callout)
            }
            if selectedBucket == nil {
                EmptyStateView(text: "先在左侧选择一个 bucket")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if isLoadingObjects {
                LoadingIndicator()
            } else if objects.isEmpty {
                EmptyStateView(text: "目录为空")
            } else {
                List(objects) { object in
                    HStack {
                        Image(systemName: object.isFolder ? "folder.fill" : "doc")
                            .foregroundStyle(object.isFolder ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(object.name)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            HStack(spacing: 8) {
                                if let metadata = object.metadata {
                                    Text("\(Format.bytes(metadata.size))  \(metadata.mimeType ?? "")")
                                }
                                if let updated = object.updatedAt {
                                    Text(Format.timestamp(updated))
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !object.isFolder {
                            Button("下载") { Task { await download(object) } }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                        Button("删除", role: .destructive) { deletingObject = object }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if object.isFolder { enterFolder(object) }
                    }
                }
                .listStyle(.inset)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Confirm

    private func deleteObjectConfirm(_ object: ServiceRoleClient.StorageObject) -> some View {
        VStack(spacing: 16) {
            Label("删除对象", systemImage: "exclamationmark.triangle.fill")
                .font(.title3.bold())
                .foregroundStyle(.red)
            Text("将从 bucket「\(selectedBucket?.name ?? "")」删除对象：\n\(currentPrefix)\(object.name)")
                .font(.callout)
            HStack {
                Spacer()
                Button("取消", role: .cancel) { deletingObject = nil }
                    .keyboardShortcut(.cancelAction)
                Button("删除", role: .destructive) {
                    deletingObject = nil
                    Task { await delete(object) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    // MARK: Actions

    private func loadBuckets() async {
        guard let service = model.service else { return }
        isLoadingBuckets = true
        defer { isLoadingBuckets = false }
        do {
            buckets = try await service.listBuckets()
        } catch {
            model.report(error, context: "获取 bucket")
        }
    }

    private func createBucket() async {
        guard let service = model.service else { return }
        do {
            try await service.createBucket(name: newBucketName, isPublic: newBucketPublic)
            newBucketName = ""
            await loadBuckets()
        } catch {
            model.report(error, context: "创建 bucket")
        }
    }

    private func deleteBucket(_ bucket: ServiceRoleClient.Bucket) async {
        guard let service = model.service else { return }
        do {
            try await service.deleteBucket(name: bucket.name)
            if selectedBucket?.name == bucket.name {
                selectedBucket = nil
                objects = []
            }
            await loadBuckets()
        } catch {
            model.report(error, context: "删除 bucket")
        }
    }

    private func loadObjects() async {
        guard let service = model.service, let bucket = selectedBucket else { return }
        isLoadingObjects = true
        defer { isLoadingObjects = false }
        do {
            objects = try await service.listObjects(bucket: bucket.name, prefix: currentPrefix)
        } catch {
            model.report(error, context: "列出对象")
        }
    }

    private func enterFolder(_ object: ServiceRoleClient.StorageObject) {
        currentPrefix = currentPrefix + object.name
        Task { await loadObjects() }
    }

    private func goUp() {
        // Drop the last path component.
        var components = currentPrefix.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if !components.isEmpty { components.removeLast() }
        currentPrefix = components.isEmpty ? "" : components.joined(separator: "/") + "/"
        Task { await loadObjects() }
    }

    private func uploadPanel() {
        guard let service = model.service, let bucket = selectedBucket else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "选择要上传到 \(bucket.name)/\(currentPrefix) 的文件"
        if panel.runModal() == .OK {
            Task {
                do {
                    for url in panel.urls {
                        let data = try Data(contentsOf: url)
                        let mimeType = Self.mimeType(for: url)
                        try await service.uploadObject(
                            bucket: bucket.name,
                            path: currentPrefix + url.lastPathComponent,
                            data: data,
                            mimeType: mimeType)
                    }
                    await loadObjects()
                } catch {
                    model.report(error, context: "上传对象")
                }
            }
        }
    }

    private func download(_ object: ServiceRoleClient.StorageObject) async {
        guard let service = model.service, let bucket = selectedBucket else { return }
        do {
            let data = try await service.downloadObject(
                bucket: bucket.name, path: currentPrefix + object.name)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = object.name
            if panel.runModal() == .OK, let target = panel.url {
                try data.write(to: target)
            }
        } catch {
            model.report(error, context: "下载对象")
        }
    }

    private func delete(_ object: ServiceRoleClient.StorageObject) async {
        guard let service = model.service, let bucket = selectedBucket else { return }
        do {
            try await service.deleteObject(
                bucket: bucket.name, path: currentPrefix + object.name)
            await loadObjects()
        } catch {
            model.report(error, context: "删除对象")
        }
    }

    private static func mimeType(for url: URL) -> String {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        return type.preferredMIMEType ?? "application/octet-stream"
    }
}
