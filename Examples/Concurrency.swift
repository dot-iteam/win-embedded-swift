// Swift 6.4.2 requires an explicit concurrency import in Embedded mode on Windows.
#if canImport(_Concurrency)
import _Concurrency
#endif
actor Counter {
    private var value = 0

    func increment() -> Int {
        value += 1
        return value
    }
}

@main
struct ConcurrencyProbe {
    static func main() async {
        let counter = Counter()
        let sum = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    await Task.yield()
                    return await counter.increment()
                }
            }
            var sum = 0
            for await value in group {
                sum += value
            }
            return sum
        }
        async let next = counter.increment()
        let task = Task { await counter.increment() }
        let pair = await next + task.value
        precondition(sum == 36 && pair == 19)
        print(sum + pair)
    }
}
