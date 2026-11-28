struct AppVersion: Equatable, Comparable, CustomStringConvertible {
  let major: Int
  let minor: Int
  let patch: Int
  static let zero = AppVersion(major: 0, minor: 0, patch: 0)
  private init(major: Int, minor: Int, patch: Int) {
    self.major = major; self.minor = minor; self.patch = patch
  }
  init?(_ text: String) {
    let parts=text.split(separator:".",omittingEmptySubsequences:false)
    guard parts.count==3,parts.allSatisfy({!$0.isEmpty && $0.utf8.allSatisfy{48...57 ~= $0}}),
      let major=Int(parts[0]),let minor=Int(parts[1]),let patch=Int(parts[2]) else {return nil}
    self.major=major;self.minor=minor;self.patch=patch
  }
  var description:String {"\(major).\(minor).\(patch)"}
  static func <(lhs:Self,rhs:Self)->Bool {
    if lhs.major != rhs.major {return lhs.major<rhs.major}
    if lhs.minor != rhs.minor {return lhs.minor<rhs.minor}
    return lhs.patch<rhs.patch
  }
}
