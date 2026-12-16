import Foundation

@objc protocol ResourceProbeXPCProtocol {
    func inspectFolder(_ bookmark: Data, reply: @escaping (String) -> Void)
}
