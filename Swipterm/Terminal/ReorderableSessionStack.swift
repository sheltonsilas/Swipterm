import Perception
import SwiftUI
import UniformTypeIdentifiers

struct ReorderableSessionStack<Content: View>: View {
    let sessionManager: TerminalSessionManager
    let axis: Axis
    let spacing: CGFloat
    var edgeScroller: TabEdgeScroller? = nil
    @ViewBuilder let content: (TerminalSession) -> Content
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        WithPerceptionTracking {
            if #available(iOS 16, *) {
                if let edgeScroller {
                    stack {
                        ForEach(sessionManager.sessions) { session in
                            content(session).draggable(SessionDrag(id: session.id))
                        }
                    }
                    .onDrop(of: [SessionDrag.contentType], delegate: LegacyTabDrop(
                        edgeScroller: edgeScroller,
                        sessionManager: sessionManager,
                        spacing: spacing,
                        layoutDirection: layoutDirection
                    ))
                } else {
                    stack {
                        ForEach(sessionManager.sessions) { session in
                            content(session)
                                .draggable(SessionDrag(id: session.id))
                                .dropDestination(for: SessionDrag.self) { items, _ in
                                    withAnimation {
                                        sessionManager.moveSessions(Set(items.map(\.id)), onto: session.id)
                                    }
                                }
                        }
                    }
                }
            } else if let edgeScroller {
                stack {
                    ForEach(sessionManager.sessions) { session in
                        content(session).onDrag { SessionDrag(id: session.id).itemProvider }
                    }
                }
                .onDrop(of: [SessionDrag.contentType], delegate: LegacyTabDrop(
                    edgeScroller: edgeScroller,
                    sessionManager: sessionManager,
                    spacing: spacing,
                    layoutDirection: layoutDirection
                ))
            } else {
                stack {
                    ForEach(sessionManager.sessions) { session in
                        content(session)
                            .onDrag { SessionDrag(id: session.id).itemProvider }
                            .onDrop(of: [SessionDrag.contentType], isTargeted: nil) { providers in
                                SessionDrag.load(from: providers) { dragged in
                                    withAnimation {
                                        _ = sessionManager.moveSessions(dragged, onto: session.id)
                                    }
                                }
                                return true
                            }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func stack(@ViewBuilder items: () -> some View) -> some View {
        if axis == .horizontal {
            HStack(spacing: spacing, content: items)
        } else {
            LazyVStack(spacing: spacing, content: items)
        }
    }
}

nonisolated struct SessionDrag: Codable {
    let id: UUID
    static let contentType = UTType(exportedAs: "io.nekohasekai.swipterm.session", conformingTo: .item)

    var itemProvider: NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.contentType.identifier, visibility: .ownProcess) { completion in
            completion(try! JSONEncoder().encode(self), nil)
            return nil
        }
        return provider
    }

    @MainActor
    static func load(from providers: [NSItemProvider], completion: @escaping @MainActor (Set<UUID>) -> Void) {
        var pending = providers.count
        var dragged = Set<UUID>()
        let receive: @MainActor @Sendable (SessionDrag) -> Void = { item in
            dragged.insert(item.id)
            pending -= 1
            guard pending == 0 else { return }
            completion(dragged)
        }
        for provider in providers {
            _ = provider.loadDataRepresentation(forTypeIdentifier: contentType.identifier) { data, _ in
                let item = try! JSONDecoder().decode(SessionDrag.self, from: data!)
                Task { @MainActor in receive(item) }
            }
        }
    }
}

@available(iOS 16, *)
nonisolated extension SessionDrag: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType)
            .visibility(.ownProcess)
    }
}
