// Checks `meltTogether` in MeltShader.swift. Not part of the submitted app.
import Foundation
import Metal

let kernelSource = """

kernel void checkMelt(device const float3 *input [[buffer(0)]],
                      device float *output [[buffer(1)]],
                      uint i [[thread_position_in_grid]]) {
    output[i] = meltTogether(input[i].x, input[i].y, input[i].z);
}
"""

func run(_ cases: [SIMD3<Float>]) throws -> [Float] {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw CocoaError(.featureUnsupported)
    }
    let library = try device.makeLibrary(source: meltShaderSource + kernelSource, options: nil)
    let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "checkMelt")!)
    let input = device.makeBuffer(bytes: cases, length: MemoryLayout<SIMD3<Float>>.stride * cases.count)!
    let output = device.makeBuffer(length: MemoryLayout<Float>.stride * cases.count)!
    let commands = queue.makeCommandBuffer()!
    let encoder = commands.makeComputeCommandEncoder()!
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(input, offset: 0, index: 0)
    encoder.setBuffer(output, offset: 0, index: 1)
    encoder.dispatchThreads(MTLSize(width: cases.count, height: 1, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    let values = output.contents().bindMemory(to: Float.self, capacity: cases.count)
    return Array(UnsafeBufferPointer(start: values, count: cases.count))
}

let steps = stride(from: Float(-1), through: 2, by: 0.25)
let pairs = steps.flatMap { a in steps.map { b in (a, b) } }
let amounts: [Float] = [0, 0.1, 0.4, 0.7, 1]

do {
    let table = try amounts.map { k in try run(pairs.map { SIMD3($0.0, $0.1, k) }) }
    let swapped = try amounts.map { k in try run(pairs.map { SIMD3($0.1, $0.0, k) }) }
    let nearest = pairs.map { min($0.0, $0.1) }
    let small: Float = 0.0005
    var failures = 0

    func check(_ name: String, _ passed: Bool, hint: String) {
        print(passed ? "  ✅ \(name)" : "  ❌ \(name)\n     ヒント：\(hint)")
        if !passed { failures += 1 }
    }

    check("計算できない値（NaNや無限大）が出ない", table.joined().allSatisfy(\.isFinite),
          hint: "k が0のとき、0で割っていないか")
    if failures > 0 {
        print("\n先にここを直すと、残りの項目を調べられます。")
        exit(1)
    }
    check("Meltが0なら min(a, b) と同じ", zip(table[0], nearest).allSatisfy { abs($0 - $1) < small },
          hint: "k = 0 を式に入れて、手で計算してみる")
    check("つなぎ目（a と b が同じ）で値が下がる",
          pairs.indices.filter { pairs[$0].0 == pairs[$0].1 }.allSatisfy { table[2][$0] < nearest[$0] - small },
          hint: "まだ溶けていない。差が小さい場所で、min より小さい値にする")
    check("min(a, b) より大きくならない",
          table.allSatisfy { zip($0, nearest).allSatisfy { $0 <= $1 + small } },
          hint: "足し算と引き算の向きを確かめる")
    check("a と b を入れ替えても同じ",
          zip(table, swapped).allSatisfy { zip($0, $1).allSatisfy { abs($0 - $1) < small } },
          hint: "差は絶対値で考える")
    check("Meltを上げるほど、よく溶ける",
          zip(table, table.dropFirst()).allSatisfy { zip($0, $1).allSatisfy { $1 <= $0 + small } },
          hint: "k が大きいほど、引く量も大きくなるか")

    print(failures == 0 ? "\n課題1の条件をすべて満たしました。最後は目で見て確かめてください。" : "\nあと\(failures)項目です。")
    exit(failures == 0 ? 0 : 1)
} catch {
    print("  ❌ シェーダーを読み込めません。次のエラーを直してください。\n\(error)")
    exit(2)
}
