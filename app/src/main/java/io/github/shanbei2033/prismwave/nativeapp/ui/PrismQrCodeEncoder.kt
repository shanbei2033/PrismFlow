package io.github.shanbei2033.prismwave.nativeapp.ui

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import kotlin.math.abs

/**
 * Self-contained ISO/IEC 18004 QR Code encoder (Byte mode, Error Correction Level M,
 * Versions 1..10, up to 213 UTF-8 bytes) with crisp nearest-neighbor ARGB bitmap rendering
 * and a standard 4-module white quiet zone so NetEase's QR scanner reads every code reliably.
 */
internal data class PrismQrMatrix(
    val version: Int,
    val size: Int,
    val mask: Int,
    val modules: BooleanArray,
) {
    fun get(x: Int, y: Int): Boolean = modules[y * size + x]

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is PrismQrMatrix) return false
        return version == other.version && size == other.size && mask == other.mask && modules.contentEquals(other.modules)
    }

    override fun hashCode(): Int {
        var result = version
        result = 31 * result + size
        result = 31 * result + mask
        result = 31 * result + modules.contentHashCode()
        return result
    }
}

internal object PrismQrCodeEncoder {
    private const val EC_LEVEL_M_FORMAT_BITS = 0 // ISO/IEC 18004: L=1, M=0, Q=3, H=2
    private const val GF_PRIMITIVE = 0x11D

    private data class VersionSpec(
        val version: Int,
        val totalCodewords: Int,
        val ecCodewordsPerBlock: Int,
        val group1Blocks: Int,
        val group1DataCodewords: Int,
        val group2Blocks: Int = 0,
        val group2DataCodewords: Int = 0,
        val alignmentCenters: IntArray,
    ) {
        val totalDataCodewords: Int
            get() = group1Blocks * group1DataCodewords + group2Blocks * group2DataCodewords
        val byteCountBits: Int
            get() = if (version <= 9) 8 else 16
        val maxBytePayload: Int
            get() = (totalDataCodewords * 8 - 4 - byteCountBits) / 8
    }

    // ISO/IEC 18004 Table 9 — Error Correction Level M, Versions 1..10.
    private val versionSpecs = arrayOf(
        VersionSpec(1, 26, 10, 1, 16, 0, 0, intArrayOf()),
        VersionSpec(2, 44, 16, 1, 28, 0, 0, intArrayOf(6, 18)),
        VersionSpec(3, 70, 26, 1, 44, 0, 0, intArrayOf(6, 22)),
        VersionSpec(4, 100, 18, 2, 32, 0, 0, intArrayOf(6, 26)),
        VersionSpec(5, 134, 24, 2, 43, 0, 0, intArrayOf(6, 30)),
        VersionSpec(6, 172, 16, 4, 27, 0, 0, intArrayOf(6, 34)),
        VersionSpec(7, 196, 18, 4, 31, 0, 0, intArrayOf(6, 22, 38)),
        VersionSpec(8, 242, 22, 2, 38, 2, 39, intArrayOf(6, 24, 42)),
        VersionSpec(9, 292, 22, 3, 36, 2, 37, intArrayOf(6, 26, 46)),
        VersionSpec(10, 346, 26, 4, 43, 1, 44, intArrayOf(6, 28, 50)),
    )

    fun encode(text: String): PrismQrMatrix? {
        if (text.isEmpty()) return null
        val payload = text.encodeToByteArray()
        val spec = versionSpecs.firstOrNull { payload.size <= it.maxBytePayload } ?: return null
        val dataCodewords = buildDataCodewords(payload, spec)
        val allCodewords = interleaveWithEcc(dataCodewords, spec)
        val size = 17 + 4 * spec.version
        val baseModules = BooleanArray(size * size)
        val isFunction = BooleanArray(size * size)

        drawFunctionPatterns(spec, size, baseModules, isFunction)
        drawCodewords(allCodewords, size, baseModules, isFunction)

        var bestMask = 0
        var bestPenalty = Int.MAX_VALUE
        var bestModules = baseModules
        for (mask in 0..7) {
            val candidate = baseModules.copyOf()
            applyMask(mask, size, candidate, isFunction)
            drawFormatBits(mask, size, candidate, isFunction)
            val penalty = penaltyScore(candidate, size)
            if (penalty < bestPenalty) {
                bestPenalty = penalty
                bestMask = mask
                bestModules = candidate
            }
        }
        return PrismQrMatrix(spec.version, size, bestMask, bestModules)
    }

    fun renderBitmap(
        text: String,
        targetSizePx: Int = 560,
        quietZoneModules: Int = 4,
    ): Bitmap? {
        val matrix = encode(text) ?: return null
        val quiet = quietZoneModules.coerceAtLeast(4)
        val totalModules = matrix.size + quiet * 2
        val modulePx = (targetSizePx / totalModules).coerceAtLeast(4)
        val actualSize = totalModules * modulePx
        val pixels = IntArray(actualSize * actualSize) { AndroidColor.WHITE }
        for (y in 0 until matrix.size) {
            for (x in 0 until matrix.size) {
                if (!matrix.get(x, y)) continue
                val startX = (x + quiet) * modulePx
                val startY = (y + quiet) * modulePx
                for (dy in 0 until modulePx) {
                    val rowOffset = (startY + dy) * actualSize + startX
                    for (dx in 0 until modulePx) {
                        pixels[rowOffset + dx] = AndroidColor.BLACK
                    }
                }
            }
        }
        return Bitmap.createBitmap(pixels, actualSize, actualSize, Bitmap.Config.ARGB_8888)
    }

    private fun buildDataCodewords(payload: ByteArray, spec: VersionSpec): ByteArray {
        val bits = ArrayList<Int>(spec.totalDataCodewords * 8)
        fun appendBits(value: Int, count: Int) {
            for (shift in count - 1 downTo 0) {
                bits.add((value ushr shift) and 1)
            }
        }
        // Byte mode indicator: 0100
        appendBits(0b0100, 4)
        appendBits(payload.size, spec.byteCountBits)
        for (b in payload) {
            appendBits(b.toInt() and 0xFF, 8)
        }
        val capacityBits = spec.totalDataCodewords * 8
        val terminator = minOf(4, capacityBits - bits.size)
        repeat(terminator) { bits.add(0) }
        while (bits.size % 8 != 0) bits.add(0)

        val out = ByteArray(spec.totalDataCodewords)
        var byteIndex = 0
        var bitCursor = 0
        while (bitCursor < bits.size) {
            var value = 0
            for (i in 0 until 8) {
                value = (value shl 1) or bits[bitCursor + i]
            }
            out[byteIndex++] = value.toByte()
            bitCursor += 8
        }
        var padToggle = true
        while (byteIndex < out.size) {
            out[byteIndex++] = (if (padToggle) 0xEC else 0x11).toByte()
            padToggle = !padToggle
        }
        return out
    }

    internal fun reedSolomonDivisor(degree: Int): ByteArray {
        val result = ByteArray(degree)
        result[degree - 1] = 1
        var root = 1
        for (i in 0 until degree) {
            for (j in 0 until degree) {
                result[j] = gfMultiply(result[j].toInt() and 0xFF, root).toByte()
                if (j + 1 < degree) {
                    result[j] = ((result[j].toInt() and 0xFF) xor (result[j + 1].toInt() and 0xFF)).toByte()
                }
            }
            root = gfMultiply(root, 0x02)
        }
        return result
    }

    internal fun reedSolomonRemainder(data: ByteArray, divisor: ByteArray): ByteArray {
        val result = ByteArray(divisor.size)
        for (b in data) {
            val factor = (b.toInt() and 0xFF) xor (result[0].toInt() and 0xFF)
            System.arraycopy(result, 1, result, 0, result.size - 1)
            result[result.size - 1] = 0
            for (i in divisor.indices) {
                val prod = gfMultiply(divisor[i].toInt() and 0xFF, factor)
                result[i] = ((result[i].toInt() and 0xFF) xor prod).toByte()
            }
        }
        return result
    }

    internal fun gfMultiply(x: Int, y: Int): Int {
        var z = 0
        for (i in 7 downTo 0) {
            z = (z shl 1) xor ((z ushr 7) * GF_PRIMITIVE)
            z = z xor (((y ushr i) and 1) * x)
        }
        return z
    }

    private fun interleaveWithEcc(data: ByteArray, spec: VersionSpec): ByteArray {
        val divisor = reedSolomonDivisor(spec.ecCodewordsPerBlock)
        val totalBlocks = spec.group1Blocks + spec.group2Blocks
        val dataBlocks = ArrayList<ByteArray>(totalBlocks)
        val eccBlocks = ArrayList<ByteArray>(totalBlocks)
        var offset = 0
        repeat(spec.group1Blocks) {
            val block = data.copyOfRange(offset, offset + spec.group1DataCodewords)
            offset += spec.group1DataCodewords
            dataBlocks.add(block)
            eccBlocks.add(reedSolomonRemainder(block, divisor))
        }
        repeat(spec.group2Blocks) {
            val block = data.copyOfRange(offset, offset + spec.group2DataCodewords)
            offset += spec.group2DataCodewords
            dataBlocks.add(block)
            eccBlocks.add(reedSolomonRemainder(block, divisor))
        }

        val maxDataLen = maxOf(spec.group1DataCodewords, spec.group2DataCodewords)
        val result = ByteArray(spec.totalCodewords)
        var outIdx = 0
        for (i in 0 until maxDataLen) {
            for (block in dataBlocks) {
                if (i < block.size) result[outIdx++] = block[i]
            }
        }
        for (i in 0 until spec.ecCodewordsPerBlock) {
            for (ecc in eccBlocks) {
                result[outIdx++] = ecc[i]
            }
        }
        return result
    }

    private fun drawFunctionPatterns(
        spec: VersionSpec,
        size: Int,
        modules: BooleanArray,
        isFunction: BooleanArray,
    ) {
        fun setFn(x: Int, y: Int, dark: Boolean) {
            if (x in 0 until size && y in 0 until size) {
                modules[y * size + x] = dark
                isFunction[y * size + x] = true
            }
        }

        // Timing patterns (row 6 and column 6)
        for (i in 0 until size) {
            setFn(6, i, i % 2 == 0)
            setFn(i, 6, i % 2 == 0)
        }

        // 3 Finder patterns + 1-module white separators
        fun drawFinder(centerX: Int, centerY: Int) {
            for (dy in -4..4) {
                for (dx in -4..4) {
                    val dist = maxOf(abs(dx), abs(dy))
                    setFn(centerX + dx, centerY + dy, dist != 2 && dist != 4)
                }
            }
        }
        drawFinder(3, 3)
        drawFinder(size - 4, 3)
        drawFinder(3, size - 4)

        // Alignment patterns (Versions 2..10)
        val centers = spec.alignmentCenters
        for (i in centers.indices) {
            for (j in centers.indices) {
                val isTopLeft = i == 0 && j == 0
                val isTopRight = i == 0 && j == centers.lastIndex
                val isBottomLeft = i == centers.lastIndex && j == 0
                if (isTopLeft || isTopRight || isBottomLeft) continue
                val cx = centers[j]
                val cy = centers[i]
                for (dy in -2..2) {
                    for (dx in -2..2) {
                        setFn(cx + dx, cy + dy, maxOf(abs(dx), abs(dy)) != 1)
                    }
                }
            }
        }

        // Reserve format information + fixed dark module
        drawFormatBits(0, size, modules, isFunction)

        // Version information for Versions >= 7 (Golay (18, 6) BCH)
        if (spec.version >= 7) {
            var rem = spec.version
            repeat(12) {
                rem = (rem shl 1) xor ((rem ushr 11) * 0x1F25)
            }
            val bits = (spec.version shl 12) or rem
            for (i in 0 until 18) {
                val dark = ((bits ushr i) and 1) != 0
                val a = size - 11 + (i % 3)
                val b = i / 3
                setFn(b, a, dark)
                setFn(a, b, dark)
            }
        }
    }

    private fun drawFormatBits(
        mask: Int,
        size: Int,
        modules: BooleanArray,
        isFunction: BooleanArray,
    ) {
        val data = (EC_LEVEL_M_FORMAT_BITS shl 3) or mask
        var rem = data
        repeat(10) {
            rem = (rem shl 1) xor ((rem ushr 9) * 0x537)
        }
        val bits = ((data shl 10) or rem) xor 0x5412

        fun setFn(x: Int, y: Int, dark: Boolean) {
            modules[y * size + x] = dark
            isFunction[y * size + x] = true
        }
        fun bit(index: Int) = ((bits ushr index) and 1) != 0

        // Copy 1 (top-left)
        for (i in 0..5) setFn(8, i, bit(i))
        setFn(8, 7, bit(6))
        setFn(8, 8, bit(7))
        setFn(7, 8, bit(8))
        for (i in 9..14) setFn(14 - i, 8, bit(i))

        // Copy 2 (top-right + bottom-left)
        for (i in 0..7) setFn(size - 1 - i, 8, bit(i))
        for (i in 8..14) setFn(8, size - 15 + i, bit(i))
        // Fixed dark module at (8, size - 8)
        setFn(8, size - 8, true)
    }

    private fun drawCodewords(
        codewords: ByteArray,
        size: Int,
        modules: BooleanArray,
        isFunction: BooleanArray,
    ) {
        var bitIndex = 0
        val totalBits = codewords.size * 8
        var right = size - 1
        while (right >= 1) {
            if (right == 6) right = 5
            for (vert in 0 until size) {
                for (j in 0..1) {
                    val x = right - j
                    val upward = ((right + 1) and 2) == 0
                    val y = if (upward) size - 1 - vert else vert
                    val idx = y * size + x
                    if (!isFunction[idx]) {
                        val dark = if (bitIndex < totalBits) {
                            val cw = codewords[bitIndex ushr 3].toInt() and 0xFF
                            ((cw ushr (7 - (bitIndex and 7))) and 1) != 0
                        } else {
                            false
                        }
                        modules[idx] = dark
                        bitIndex++
                    }
                }
            }
            right -= 2
        }
    }

    private fun applyMask(
        mask: Int,
        size: Int,
        modules: BooleanArray,
        isFunction: BooleanArray,
    ) {
        for (y in 0 until size) {
            for (x in 0 until size) {
                val idx = y * size + x
                if (isFunction[idx]) continue
                val invert = when (mask) {
                    0 -> (x + y) % 2 == 0
                    1 -> y % 2 == 0
                    2 -> x % 3 == 0
                    3 -> (x + y) % 3 == 0
                    4 -> (y / 2 + x / 3) % 2 == 0
                    5 -> (x * y) % 2 + (x * y) % 3 == 0
                    6 -> ((x * y) % 2 + (x * y) % 3) % 2 == 0
                    7 -> ((x + y) % 2 + (x * y) % 3) % 2 == 0
                    else -> false
                }
                if (invert) modules[idx] = !modules[idx]
            }
        }
    }

    private fun penaltyScore(modules: BooleanArray, size: Int): Int {
        var score = 0
        // Rule 1: adjacent modules in row/column with same color
        for (y in 0 until size) {
            var runColor = modules[y * size]
            var runLen = 1
            for (x in 1 until size) {
                val color = modules[y * size + x]
                if (color == runColor) {
                    runLen++
                    if (runLen == 5) score += 3 else if (runLen > 5) score += 1
                } else {
                    runColor = color
                    runLen = 1
                }
            }
        }
        for (x in 0 until size) {
            var runColor = modules[x]
            var runLen = 1
            for (y in 1 until size) {
                val color = modules[y * size + x]
                if (color == runColor) {
                    runLen++
                    if (runLen == 5) score += 3 else if (runLen > 5) score += 1
                } else {
                    runColor = color
                    runLen = 1
                }
            }
        }
        // Rule 2: 2x2 blocks of same color
        for (y in 0 until size - 1) {
            for (x in 0 until size - 1) {
                val c = modules[y * size + x]
                if (c == modules[y * size + x + 1] &&
                    c == modules[(y + 1) * size + x] &&
                    c == modules[(y + 1) * size + x + 1]
                ) {
                    score += 3
                }
            }
        }
        // Rule 3: finder-like 1:1:3:1:1 patterns in rows and columns
        fun countFinderLike(getAt: (Int) -> Boolean): Int {
            var found = 0
            for (i in 0..size - 11) {
                val m0 = getAt(i); val m1 = getAt(i + 1); val m2 = getAt(i + 2); val m3 = getAt(i + 3)
                val m4 = getAt(i + 4); val m5 = getAt(i + 5); val m6 = getAt(i + 6); val m7 = getAt(i + 7)
                val m8 = getAt(i + 8); val m9 = getAt(i + 9); val m10 = getAt(i + 10)
                val p1 = m0 && !m1 && m2 && m3 && m4 && !m5 && m6 && !m7 && !m8 && !m9 && !m10
                val p2 = !m0 && !m1 && !m2 && !m3 && m4 && !m5 && m6 && m7 && m8 && !m9 && m10
                if (p1 || p2) found++
            }
            return found * 40
        }
        for (y in 0 until size) score += countFinderLike { x -> modules[y * size + x] }
        for (x in 0 until size) score += countFinderLike { y -> modules[y * size + x] }

        // Rule 4: dark module balance
        var darkCount = 0
        for (m in modules) if (m) darkCount++
        val total = size * size
        val k = (abs(darkCount * 20 - total * 10) + total - 1) / total - 1
        score += maxOf(0, k) * 10
        return score
    }
}
