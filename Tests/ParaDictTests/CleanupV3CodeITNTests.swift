import Testing

@testable import ParaDict

struct CleanupV3CodeITNTests {
  @Test(arguments: [
    "token count", "tuple variant", "blank fill blank file", "extra slash icon",
    "forward slash key", "dot product", "dot product vector", "trailing slash path",
    "look at this", "weird extra slash icon", "foo slash", "camel case",
  ])
  func leavesProseAlone(text: String) {
    #expect(CleanupV3ITN.code(text.split(separator: " ").map(String.init)) == nil)
  }

  @Test(arguments: [
    ("src slash main dot rs", "src/main.rs"),
    ("foo forward slash bar", "foo/bar"),
    ("foo underscore bar", "foo_bar"),
    ("foo colon colon bar", "foo::bar"),
    ("dash dash dry dash run", "--dry-run"),
    ("dot env", ".env"),
    ("at slash components", "@/components"),
    ("use state", "useState"),
    ("get user by id", "getUserById"),
    ("camel case tuple variant", "tupleVariant"),
    ("useLocal storage", "useLocalStorage"),
  ])
  func stillFormatsRecognizedCode(text: String, expected: String) {
    #expect(CleanupV3ITN.code(text.split(separator: " ").map(String.init)) == expected)
  }
}
