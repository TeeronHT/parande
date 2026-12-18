import Foundation

struct RegressionFailure: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func expect(
    _ condition: @autoclosure () throws -> Bool,
    _ message: @autoclosure () -> String = "Assertion failed",
    file: StaticString = #filePath,
    line: UInt = #line
) throws {
    guard try condition() else {
        throw RegressionFailure(message: "\(file):\(line): \(message())")
    }
}

func expectRejection(
    _ label: String, _ operation: () throws -> Void, file: StaticString = #filePath, line: UInt = #line
) throws {
    do { try operation() } catch { return }
    throw RegressionFailure(message: "\(file):\(line): Expected rejection: \(label)")
}
