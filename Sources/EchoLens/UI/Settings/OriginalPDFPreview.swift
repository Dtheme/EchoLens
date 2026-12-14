import PDFKit
import SwiftUI

struct OriginalPDFPreview: NSViewRepresentable {
    let url: URL
    let targetPageNumber: Int
    let onPageChange: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.pageChanged(_:)),
            name: .PDFViewPageChanged, object: view
        )
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        context.coordinator.update(view, from: self)
    }

    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator, name: .PDFViewPageChanged, object: view)
        coordinator.pendingChange?.cancel()
    }

    @MainActor
    final class Coordinator: NSObject {
        private var loadedURL: URL?
        private var requestedPage = 1
        private var reportedPage = 1
        private var isNavigating = false
        private var onPageChange: ((Int) -> Void)?
        fileprivate var pendingChange: Task<Void, Never>?

        func update(_ view: PDFView, from preview: OriginalPDFPreview) {
            onPageChange = preview.onPageChange
            let fileChanged = loadedURL != preview.url
            guard fileChanged || requestedPage != preview.targetPageNumber else { return }
            requestedPage = preview.targetPageNumber
            // A page echoed back by SwiftUI must not interrupt an ongoing scroll.
            guard fileChanged || requestedPage != reportedPage else { return }

            pendingChange?.cancel()
            isNavigating = true
            defer { isNavigating = false }
            if fileChanged {
                loadedURL = preview.url
                let scoped = preview.url.startAccessingSecurityScopedResource()
                defer { if scoped { preview.url.stopAccessingSecurityScopedResource() } }
                view.document = PDFDocument(url: preview.url)
            }

            reportedPage = requestedPage
            guard let document = view.document, requestedPage > 0, requestedPage <= document.pageCount,
                  let page = document.page(at: requestedPage - 1), view.currentPage !== page else { return }
            view.go(to: page)
        }

        @objc func pageChanged(_ notification: Notification) {
            guard !isNavigating, let view = notification.object as? PDFView else { return }
            pendingChange?.cancel()
            pendingChange = Task { @MainActor [weak self, weak view] in
                guard !Task.isCancelled, let self, let document = view?.document,
                      let page = view?.currentPage else { return }
                let index = document.index(for: page)
                guard (0..<document.pageCount).contains(index), index + 1 != self.reportedPage else { return }
                self.reportedPage = index + 1
                self.onPageChange?(index + 1)
            }
        }
    }
}
