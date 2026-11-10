import Foundation
import Combine

final class NavigationHistory: ObservableObject {
    @Published private(set) var canGoBack:    Bool = false
    @Published private(set) var canGoForward: Bool = false

    func update(canBack: Bool, canForward: Bool) {
        if canGoBack    != canBack    { canGoBack    = canBack }
        if canGoForward != canForward { canGoForward = canForward }
    }
}
