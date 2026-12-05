import Testing
@testable import PPSRVINCheckCore

struct AppErrorTests {
    @Test func categoriesAreStable() {
        #expect(AppError.cancelled != AppError.timeout)
        #expect(AppError.network("x") == AppError.network("x"))
        #expect(AppError.security("vault") != AppError.persistence("disk"))
    }
}
