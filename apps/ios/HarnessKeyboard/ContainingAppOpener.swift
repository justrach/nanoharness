import Foundation
import ObjectiveC
import UIKit

@MainActor
enum ContainingAppOpener {
    private typealias OpenURLIMP = @convention(c) (
        AnyObject,
        Selector,
        NSURL,
        NSDictionary,
        (@convention(block) (Bool) -> Void)?
    ) -> Void

    @discardableResult
    static func openURL(_ url: URL, from responderStart: UIResponder?) -> Bool {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var current: UIResponder? = responderStart
        while let responder = current {
            if responder.responds(to: selector),
               let cls = object_getClass(responder),
               let method = class_getInstanceMethod(cls, selector) {
                let imp = method_getImplementation(method)
                let fn = unsafeBitCast(imp, to: OpenURLIMP.self)
                fn(responder, selector, url as NSURL, NSDictionary(), nil)
                return true
            }
            current = responder.next
        }
        return false
    }
}
