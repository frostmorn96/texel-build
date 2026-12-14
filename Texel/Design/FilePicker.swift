import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Every file and folder picker in Texel opens through `.texelFileImporter`, which takes the same parameters as SwiftUI's
/// `.fileImporter` and hands back the same URLs: the picked files in place, security-scoped, never copies.
///
/// On iPad, Texel presents `UIDocumentPickerViewController` itself, as a form sheet from the top-most view controller of
/// the window the screen is in, and keeps it a sheet (see `adaptivePresentationStyle`). Players reported SwiftUI's
/// picker broken on iPad: on an M5 iPad Pro (Texel 1.0.5, Dec 2026) Add Games, opened from the library, showed a
/// full-screen browser that stayed "a black screen with the grey side bar", for files and folders alike, while the
/// sheet-sized browser of Settings › System files worked; on an iPad mini (1.0.4) a browser looped, flashed and closed
/// Texel. Neither reproduced in the iPadOS 27 simulator. iPhone keeps SwiftUI's `.fileImporter`, unchanged.
///
/// On every device, while a picker is open the game controller and hardware keyboard don't drive the screen under it:
/// Escape (or the controller's Back) used to close Add Games under the open browser, M opened the quick menu, and Return
/// or Space ran Choose files again under it (switching an open folder browser's types to files).
enum FilePicker {
    /// Whether this device uses Texel's own UIKit presentation. Test switch: `-filePicker swiftui` or `-filePicker uikit`.
    static let usesUIKit: Bool = {
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-filePicker"), at + 1 < arguments.count {
            return arguments[at + 1] == "uikit"
        }
        // The iPad build on a Mac keeps SwiftUI's picker, which opens the Mac's own open panel.
        return UIDevice.current.userInterfaceIdiom == .pad && !MacSupport.isMac
    }()

    /// The controller and keyboard commands go nowhere while a picker is open (see above).
    @MainActor static func holdInput(_ held: Bool) {
        guard let pad = TexelObjects.shared?.pad else { return }
        if held {
            pad.push(inputHolder, capturesMenu: true) { _ in }
            pad.editingNativeInput = true
        } else {
            pad.pop(inputHolder)
            pad.editingNativeInput = false
        }
    }

    private static let inputHolder = "file-picker"

    /// The narrowest window the browser opens in as a sheet; below it the system's adaptive card is used.
    static let minimumSheetWindowWidth: CGFloat = 500

    /// The view controller to present from: the window's root, then whatever it presents that isn't on its way out.
    @MainActor static func presenter(in window: UIWindow) -> UIViewController? {
        var top = window.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

extension View {
    /// SwiftUI's `.fileImporter` for one file or folder, through `FilePicker`.
    func texelFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType],
                           onCompletion: @escaping (Result<URL, Error>) -> Void) -> some View {
        modifier(TexelFileImporter(isPresented: isPresented, types: allowedContentTypes, multiple: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { onCompletion(.success(url)) }
            case .failure(let error): onCompletion(.failure(error))
            }
        })
    }

    /// SwiftUI's `.fileImporter` with `allowsMultipleSelection`, through `FilePicker`.
    func texelFileImporter(isPresented: Binding<Bool>, allowedContentTypes: [UTType], allowsMultipleSelection: Bool,
                           onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View {
        modifier(TexelFileImporter(isPresented: isPresented, types: allowedContentTypes, multiple: allowsMultipleSelection,
                                   completion: onCompletion))
    }
}

private struct TexelFileImporter: ViewModifier {
    @Binding var isPresented: Bool
    let types: [UTType]
    let multiple: Bool
    let completion: (Result<[URL], Error>) -> Void

    func body(content: Content) -> some View {
        Group {
            if FilePicker.usesUIKit {
                content.background(
                    DocumentPickerPresenter(isPresented: $isPresented, types: types, multiple: multiple, completion: completion)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                )
            } else {
                content.fileImporter(isPresented: $isPresented, allowedContentTypes: types,
                                allowsMultipleSelection: multiple, onCompletion: completion)
            }
        }
        .onChange(of: isPresented) { _, shown in FilePicker.holdInput(shown) }
        .onDisappear { if isPresented { FilePicker.holdInput(false) } }
    }
}

/// Presents and dismisses a `UIDocumentPickerViewController` as `isPresented` changes, from the window this view is in.
private struct DocumentPickerPresenter: UIViewRepresentable {
    @Binding var isPresented: Bool
    let types: [UTType]
    let multiple: Bool
    let completion: (Result<[URL], Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.onWindow = { [weak coordinator = context.coordinator] in coordinator?.sync() }
        return anchor
    }

    func updateUIView(_ anchor: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.anchor = anchor
        // Not during SwiftUI's update: presenting from here would change state while views are being drawn.
        DispatchQueue.main.async { coordinator.sync() }
    }

    static func dismantleUIView(_ anchor: Anchor, coordinator: Coordinator) {
        coordinator.close()
    }

    final class Anchor: UIView {
        var onWindow: () -> Void = {}

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { onWindow() }
        }
    }

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        var parent: DocumentPickerPresenter?
        weak var anchor: UIView?
        private var picker: UIDocumentPickerViewController?
        private var attempts = 0

        func sync() {
            guard let parent else { return }
            if parent.isPresented, picker == nil {
                attempts = 0
                present()
            } else if !parent.isPresented, picker != nil {
                close()
            }
        }

        /// Presents from the top of the anchor's window. A sheet or menu still closing (the picker is often opened from a
        /// menu or a confirmation dialog) can't present yet, so this tries again for a few seconds.
        private func present() {
            guard let parent, parent.isPresented, picker == nil else { return }
            guard let window = anchor?.window, let top = FilePicker.presenter(in: window),
                  top.transitionCoordinator == nil, !top.isBeingPresented else {
                retry()
                return
            }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: parent.types, asCopy: false)
            picker.allowsMultipleSelection = parent.multiple
            picker.shouldShowFileExtensions = true
            picker.delegate = self
            picker.modalPresentationStyle = .formSheet
            picker.presentationController?.delegate = self
            self.picker = picker
            top.present(picker, animated: true) { [weak self, weak picker] in
                guard let self, let picker, self.picker === picker else { return }
                if picker.presentingViewController == nil {
                    // A refused presentation calls this at once with nothing presented: try again shortly.
                    self.picker = nil
                    self.retry()
                    return
                }
                // For problem reports from devices the simulator doesn't reproduce.
                NSLog("texel-picker shown: style %d, %@ in window %@, from %@",
                      picker.presentationController?.adaptivePresentationStyle.rawValue ?? -1,
                      NSCoder.string(for: picker.presentationController?.frameOfPresentedViewInContainerView.size ?? .zero),
                      NSCoder.string(for: window.bounds.size),
                      String(describing: type(of: top)))
            }
        }

        private func retry() {
            attempts += 1
            guard attempts <= 40 else {
                // Nothing to present from: give the screen its button back rather than leaving it stuck.
                parent?.isPresented = false
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.present() }
        }

        /// Closes the picker without a result, as when the screen under it closes.
        func close() {
            guard let picker else { return }
            self.picker = nil
            picker.delegate = nil
            if picker.presentingViewController != nil { picker.dismiss(animated: true) }
        }

        /// As SwiftUI's `.fileImporter` does: `isPresented` goes false first, then the result arrives.
        private func finish(_ result: Result<[URL], Error>?) {
            picker = nil
            let completion = parent?.completion
            if parent?.isPresented == true { parent?.isPresented = false }
            if let result { completion?(result) }
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard controller === picker else { return }
            finish(.success(urls))
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            guard controller === picker else { return }
            finish(nil)
        }

        /// The browser stays a sheet in any window wide enough for one, rather than turning full screen: the full-screen
        /// browser is the one the M5 player saw black. Narrow windows (Slide Over, a small Stage Manager window) keep
        /// the system's card.
        func adaptivePresentationStyle(for controller: UIPresentationController,
                                       traitCollection: UITraitCollection) -> UIModalPresentationStyle {
            let width = anchor?.window?.bounds.width ?? controller.containerView?.bounds.width ?? 0
            return width >= FilePicker.minimumSheetWindowWidth ? .none : .pageSheet
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard presentationController.presentedViewController === picker else { return }
            finish(nil)
        }
    }
}
