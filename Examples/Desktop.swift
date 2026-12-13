func sumOfValues() -> Int {
    var values = [Int]()
    for value in 1...20 {
        values.append(value)
    }
    let index = Int.random(in: values.indices)
    precondition(values[index] == index + 1)
    return values.reduce(0, +)
}

print(sumOfValues())
