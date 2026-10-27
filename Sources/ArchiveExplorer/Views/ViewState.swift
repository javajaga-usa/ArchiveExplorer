import SwiftUI

/// Alias for SwiftUI's `State` property wrapper. Newer SDKs declare `@State` as a
/// macro whose plugin ships only with full Xcode; using the wrapper type through an
/// alias lets the app build with just the Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>
