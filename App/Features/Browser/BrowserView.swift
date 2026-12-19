import PesoFotosCore
import SwiftUI

struct BrowserView: View {
    @Environment(AppStore.self) private var appStore
    @Environment(BrowserStore.self) private var browserStore
    @Environment(DeleteQueueStore.self) private var deleteQueueStore
    @Environment(PreviewStore.self) private var previewStore

    @Environment(\.scanDiagnostics) private var scanDiagnostics

    @State private var isPresentingSizeSheet = false
    @State private var isPresentingDiagnostics = false
    @State private var openQueueAfterSizeSheet = false

    var body: some View {
        @Bindable var deleteQueueStore = deleteQueueStore
        @Bindable var previewStore = previewStore

        let queueSummary = deleteQueueStore.summary(catalog: browserStore.catalogByID)

        NavigationStack {
            Group {
                switch browserStore.viewMode {
                case .list:
                    MediaListView(
                        items: browserStore.displayedItems,
                        maxBytes: browserStore.maxDisplayedBytes,
                        isSelecting: browserStore.isSelecting,
                        selectedIDs: browserStore.selectedIDs,
                        queuedIDs: deleteQueueStore.queuedIDs,
                        onTapItem: handleItemTap,
                        onToggleQueue: { item in
                            deleteQueueStore.toggle(item.id)
                        },
                        onSelectionChange: { ids in
                            browserStore.setSelection(ids)
                        },
                        header: {
                            browserHeader(queueSummary: queueSummary)
                        },
                        emptyState: {
                            emptyStateView
                        }
                    )
                case .grid:
                    MediaGridView(
                        items: browserStore.displayedItems,
                        isSelecting: browserStore.isSelecting,
                        selectedIDs: browserStore.selectedIDs,
                        queuedIDs: deleteQueueStore.queuedIDs,
                        onTapItem: handleItemTap,
                        onToggleQueue: { item in
                            deleteQueueStore.toggle(item.id)
                        },
                        onEnterSelectionAndSelect: { item in
                            browserStore.setSelecting(true)
                            browserStore.toggleSelection(for: item.id)
                        },
                        onSelectionChange: { ids in
                            browserStore.setSelection(ids)
                        },
                        header: {
                            browserHeader(queueSummary: queueSummary)
                        },
                        emptyState: {
                            emptyStateView
                        }
                    )
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(String(localized: "app.name"))
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        browserStore.setViewMode(browserStore.viewMode == .list ? .grid : .list)
                    } label: {
                        Image(systemName: browserStore.viewMode == .list ? "square.grid.2x2" : "list.bullet")
                    }
                    .accessibilityLabel(
                        browserStore.viewMode == .list
                            ? String(localized: "browser.view.grid")
                            : String(localized: "browser.view.list")
                    )
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isPresentingSizeSheet = true
                    } label: {
                        Image(systemName: "scalemass")
                    }
                    .disabled(browserStore.displayedItems.isEmpty)
                    .accessibilityLabel("Borrar los que pesan más de…")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        ForEach(SortOption.allCases) { option in
                            Button {
                                browserStore.setSort(option)
                            } label: {
                                if browserStore.sortOption == option {
                                    Label(MediaFormatting.sortTitle(option), systemImage: "checkmark")
                                } else {
                                    Text(MediaFormatting.sortTitle(option))
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                    }
                    .accessibilityLabel("Ordenar")
                }

                ToolbarSpacer(.fixed, placement: .topBarTrailing)

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        browserStore.setSelecting(!browserStore.isSelecting)
                    } label: {
                        Text(browserStore.isSelecting ? String(localized: "browser.done") : String(localized: "browser.select"))
                    }
                }
            }
            .sheet(isPresented: $isPresentingSizeSheet, onDismiss: {
                // Open the review only once the size sheet is gone: two sheets can't overlap.
                if openQueueAfterSizeSheet {
                    openQueueAfterSizeSheet = false
                    deleteQueueStore.isPresentingSheet = true
                }
            }) {
                SizeThresholdSheet(
                    items: browserStore.displayedItems,
                    filterTitle: MediaFormatting.filterTitle(browserStore.selectedFilter),
                    onQueue: { ids in
                        deleteQueueStore.enqueue(contentsOf: ids)
                        openQueueAfterSizeSheet = true
                    },
                    onSelect: { ids in
                        browserStore.setSelecting(true)
                        browserStore.setSelection(ids)
                    }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $isPresentingDiagnostics) {
                if let scanDiagnostics {
                    ScanDiagnosticsSheet(runner: scanDiagnostics)
                }
            }
            .safeAreaBar(edge: .bottom) {
                FloatingQueueBar(
                    queuedCount: queueSummary.count,
                    queuedBytes: queueSummary.totalLocalBytes,
                    isSelecting: browserStore.isSelecting,
                    selectedCount: browserStore.selectedIDs.count,
                    onAddSelectedToQueue: {
                        deleteQueueStore.enqueue(contentsOf: browserStore.selectedIDs)
                        browserStore.setSelecting(false)
                    },
                    onClearSelection: {
                        browserStore.clearSelection()
                    },
                    onReviewQueue: {
                        deleteQueueStore.isPresentingSheet = true
                    }
                )
            }
        }
        .sheet(isPresented: $deleteQueueStore.isPresentingSheet) {
            DeleteQueueSheet(
                summary: queueSummary,
                isDeleting: deleteQueueStore.isDeleting,
                errorMessage: deleteQueueStore.lastErrorMessage,
                onRemoveItem: { id in
                    deleteQueueStore.remove(id)
                },
                onClearQueue: {
                    deleteQueueStore.clearQueue()
                },
                onConfirmDelete: {
                    Task {
                        let result = await deleteQueueStore.confirmBatchDelete(catalog: browserStore.catalogByID)
                        if let result, result.failure == nil {
                            browserStore.removeItems(ids: result.resolvedRemovedIDs)
                        }
                    }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $previewStore.presentedItem) { item in
            MediaPreviewCover(
                item: item,
                isQueued: deleteQueueStore.contains(item.id),
                onToggleQueue: {
                    deleteQueueStore.toggle(item.id)
                }
            )
        }
    }

    @ViewBuilder
    private func browserHeader(queueSummary: DeleteQueueSummary) -> some View {
        VStack(spacing: 10) {
            if appStore.authorizationState == .limited {
                LimitedAccessBanner(isPresentingPicker: appStore.isManagingLimitedLibrary) {
                    Task {
                        await appStore.manageLimitedLibrary {
                            browserStore.startScan(forceRescan: false)
                        }
                    }
                }
            }

            if deleteQueueStore.showResultBanner, let result = deleteQueueStore.lastDeleteResult {
                DeleteResultBanner(result: result) {
                    deleteQueueStore.dismissResultBanner()
                }
            }

            StorageSummaryHeader(
                totalLocalBytes: browserStore.totalLocalBytes,
                totalLocalCount: browserStore.totalLocalCount,
                queuedBytes: queueSummary.totalLocalBytes,
                queuedCount: queueSummary.count,
                progress: browserStore.progress,
                scanScope: browserStore.scanScope,
                hasCachedItems: browserStore.hasCachedItems,
                oldestCachedDate: browserStore.oldestCachedMeasurementDate,
                needsRefreshNotice: browserStore.needsRefreshNotice,
                isColdStartScan: browserStore.isColdStartScan,
                onCancelScan: {
                    browserStore.cancelScan()
                },
                onRescan: {
                    browserStore.startScan(forceRescan: true)
                },
                onClearCacheAndRescan: {
                    browserStore.clearCacheAndRescan()
                },
                onRunDiagnostics: scanDiagnostics == nil ? nil : {
                    isPresentingDiagnostics = true
                },
                onToggleVideosOnly: { videosOnly in
                    browserStore.setScanScope(videosOnly ? .videosOnly : .allMedia, restartScan: true)
                },
                onDismissRefreshNotice: {
                    browserStore.dismissRefreshNotice()
                }
            )

            FilterChipsBar(
                selectedFilter: browserStore.selectedFilter,
                stats: browserStore.filterStats,
                onSelect: { filter in
                    browserStore.setFilter(filter)
                }
            )
            .padding(.horizontal, -16)
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if browserStore.displayedItems.isEmpty && !browserStore.isScanning {
            ContentUnavailableView {
                Label("Sin elementos locales", systemImage: "internaldrive")
            } description: {
                if browserStore.progress.skippedCloudCount > 0 {
                    Text("Los elementos encontrados en este filtro solo están en iCloud o no ocupan copia local.")
                } else {
                    Text("No hay elementos locales que coincidan con el filtro seleccionado.")
                }
            } actions: {
                if browserStore.selectedFilter != .all {
                    Button("Ver todos") {
                        browserStore.setFilter(.all)
                    }
                    .buttonStyle(.glass)
                }
            }
            .padding(.vertical, 28)
        }
    }

    private func handleItemTap(_ item: MediaAssetItem) {
        if browserStore.isSelecting {
            browserStore.toggleSelection(for: item.id)
        } else {
            previewStore.present(item)
        }
    }
}

#Preview("Con datos") {
    let deps = AppDependencies.preview()
    BrowserView()
        .environment(AppStore(library: deps.library, limitedPickerPresenter: deps.limitedPickerPresenter))
        .environment(BrowserStore(scanner: deps.scanner, library: deps.library))
        .environment(DeleteQueueStore(library: deps.library))
        .environment(PreviewStore(previewMedia: deps.previewMedia))
        .environment(\.thumbnailProvider, deps.thumbnails)
}
