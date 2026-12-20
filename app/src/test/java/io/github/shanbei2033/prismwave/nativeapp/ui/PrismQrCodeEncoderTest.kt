package io.github.shanbei2033.prismwave.nativeapp.ui

import org.junit.Assert.*
import org.junit.Test

class PrismQrCodeEncoderTest {

    @Test
    fun rejectsEmptyAndOversizedPayloads() {
        assertNull(PrismQrCodeEncoder.encode(""))
        assertNull(PrismQrCodeEncoder.encode("x".repeat(220)))
    }

    @Test
    fun encodesNetEaseLoginUrlWithValidFindersFormatBchAndRoundTripPayload() {
        val url = "https://music.163.com/login?codekey=8f59f9c8-f8b3-4240-8391-863cd18c5a62"
        val matrix = PrismQrCodeEncoder.encode(url)
        assertNotNull(matrix)
        matrix!!

        assertEquals(5, matrix.version)
        assertEquals(37, matrix.size)
        assertTrue(matrix.mask in 0..7)
        assertStructuralInvariants(matrix)
        assertEquals(url, decodeByteModeLevelM(matrix))
    }

    @Test
    fun encodesVersion1ThroughVersion8WithValidVersionBchAndRoundTrip() {
        val samples = listOf(
            "hello" to 1,
            "https://music.163.com/123" to 2,
            "https://music.163.com/login?codekey=short" to 3,
            "https://music.163.com/login?codekey=" + "a".repeat(24) to 4,
            "https://music.163.com/login?codekey=" + "b".repeat(80) to 7,
            "https://music.163.com/login?codekey=" + "c".repeat(110) to 8,
            "https://music.163.com/login?codekey=" + "d".repeat(170) to 10,
        )
        for ((text, expectedVersion) in samples) {
            val matrix = PrismQrCodeEncoder.encode(text)
            assertNotNull("Expected matrix for len=${text.length}", matrix)
            matrix!!
            assertEquals("Version mismatch for len=${text.length}", expectedVersion, matrix.version)
            assertEquals(17 + 4 * expectedVersion, matrix.size)
            assertStructuralInvariants(matrix)
            assertEquals("Round-trip payload mismatch for V$expectedVersion", text, decodeByteModeLevelM(matrix))
        }
    }

    private fun assertStructuralInvariants(matrix: PrismQrMatrix) {
        val size = matrix.size
        // Verify 3 finder centers (3x3 dark) and white ring
        for ((cx, cy) in listOf(3 to 3, size - 4 to 3, 3 to size - 4)) {
            for (dy in -3..3) {
                for (dx in -3..3) {
                    val dist = maxOf(kotlin.math.abs(dx), kotlin.math.abs(dy))
                    val expectedDark = dist != 2
                    assertEquals("Finder ($cx,$cy) offset ($dx,$dy)", expectedDark, matrix.get(cx + dx, cy + dy))
                }
            }
        }
        // Verify dark module at (8, size - 8)
        assertTrue(matrix.get(8, size - 8))

        // Verify timing patterns between finders
        for (i in 8 until size - 8) {
            assertEquals("Row timing x=$i", i % 2 == 0, matrix.get(i, 6))
            assertEquals("Col timing y=$i", i % 2 == 0, matrix.get(6, i))
        }

        // Verify Format Info Copy 1 == Copy 2 and BCH(15,5) syndrome == 0
        var copy1 = 0
        for (i in 0..5) if (matrix.get(8, i)) copy1 = copy1 or (1 shl i)
        if (matrix.get(8, 7)) copy1 = copy1 or (1 shl 6)
        if (matrix.get(8, 8)) copy1 = copy1 or (1 shl 7)
        if (matrix.get(7, 8)) copy1 = copy1 or (1 shl 8)
        for (i in 9..14) if (matrix.get(14 - i, 8)) copy1 = copy1 or (1 shl i)

        var copy2 = 0
        for (i in 0..7) if (matrix.get(size - 1 - i, 8)) copy2 = copy2 or (1 shl i)
        for (i in 8..14) if (matrix.get(8, size - 15 + i)) copy2 = copy2 or (1 shl i)

        assertEquals("Format info copies must match", copy1, copy2)
        val unmaskedFormat = copy1 xor 0x5412
        val data5 = unmaskedFormat ushr 10
        assertEquals("EC Level M indicator must be 0", 0, data5 ushr 3)
        assertEquals("Mask in format bits must match matrix.mask", matrix.mask, data5 and 7)
        // BCH remainder mod 0x537 must be 0
        var rem = unmaskedFormat
        for (shift in 4 downTo 0) {
            if (((rem ushr (shift + 10)) and 1) != 0) rem = rem xor (0x537 shl shift)
        }
        assertEquals("Format BCH syndrome must be 0", 0, rem)

        // Verify Version Info for Version >= 7
        if (matrix.version >= 7) {
            var vBl = 0
            var vTr = 0
            for (i in 0 until 18) {
                val a = size - 11 + (i % 3)
                val b = i / 3
                if (matrix.get(b, a)) vBl = vBl or (1 shl i)
                if (matrix.get(a, b)) vTr = vTr or (1 shl i)
            }
            assertEquals("Version info blocks must match", vBl, vTr)
            assertEquals(matrix.version, vBl ushr 12)
            var vRem = vBl
            for (shift in 5 downTo 0) {
                if (((vRem ushr (shift + 12)) and 1) != 0) vRem = vRem xor (0x1F25 shl shift)
            }
            assertEquals("Version Golay BCH syndrome must be 0", 0, vRem)
        }
    }

    /**
     * Independent ISO/IEC 18004 decoder verifying unmasking, zigzag reading,
     * de-interleaving, zero Reed-Solomon error syndrome on every block, and Byte-mode UTF-8 payload.
     */
    private fun decodeByteModeLevelM(matrix: PrismQrMatrix): String {
        val size = matrix.size
        val version = matrix.version
        val alignCenters = when (version) {
            1 -> intArrayOf()
            2 -> intArrayOf(6, 18)
            3 -> intArrayOf(6, 22)
            4 -> intArrayOf(6, 26)
            5 -> intArrayOf(6, 30)
            6 -> intArrayOf(6, 34)
            7 -> intArrayOf(6, 22, 38)
            8 -> intArrayOf(6, 24, 42)
            9 -> intArrayOf(6, 26, 46)
            10 -> intArrayOf(6, 28, 50)
            else -> error("Unsupported version $version")
        }
        val isFn = BooleanArray(size * size)
        fun mark(x: Int, y: Int) { if (x in 0 until size && y in 0 until size) isFn[y * size + x] = true }
        for (i in 0 until size) { mark(6, i); mark(i, 6) }
        for ((cx, cy) in listOf(3 to 3, size - 4 to 3, 3 to size - 4)) {
            for (dy in -4..4) for (dx in -4..4) mark(cx + dx, cy + dy)
        }
        for (i in alignCenters.indices) for (j in alignCenters.indices) {
            if ((i == 0 && j == 0) || (i == 0 && j == alignCenters.lastIndex) || (i == alignCenters.lastIndex && j == 0)) continue
            for (dy in -2..2) for (dx in -2..2) mark(alignCenters[j] + dx, alignCenters[i] + dy)
        }
        for (i in 0..8) { mark(8, i); mark(i, 8) }
        for (i in 0..7) { mark(size - 1 - i, 8); mark(8, size - 1 - i) }
        if (version >= 7) {
            for (i in 0 until 18) {
                val a = size - 11 + (i % 3); val b = i / 3
                mark(b, a); mark(a, b)
            }
        }

        // Read unmasked bits in zigzag order
        val bits = ArrayList<Int>()
        var right = size - 1
        while (right >= 1) {
            if (right == 6) right = 5
            for (vert in 0 until size) {
                for (j in 0..1) {
                    val x = right - j
                    val upward = ((right + 1) and 2) == 0
                    val y = if (upward) size - 1 - vert else vert
                    if (!isFn[y * size + x]) {
                        val invert = when (matrix.mask) {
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
                        val bit = matrix.get(x, y) xor invert
                        bits.add(if (bit) 1 else 0)
                    }
                }
            }
            right -= 2
        }

        val cwCount = bits.size / 8
        val allCw = ByteArray(cwCount) { i ->
            var v = 0
            for (b in 0..7) v = (v shl 1) or bits[i * 8 + b]
            v.toByte()
        }

        // Block geometry for Level M (g1Blocks, g1Data, g2Blocks, g2Data, ecPerBlock)
        val geom = when (version) {
            1 -> intArrayOf(1, 16, 0, 0, 10)
            2 -> intArrayOf(1, 28, 0, 0, 16)
            3 -> intArrayOf(1, 44, 0, 0, 26)
            4 -> intArrayOf(2, 32, 0, 0, 18)
            5 -> intArrayOf(2, 43, 0, 0, 24)
            6 -> intArrayOf(4, 27, 0, 0, 16)
            7 -> intArrayOf(4, 31, 0, 0, 18)
            8 -> intArrayOf(2, 38, 2, 39, 22)
            9 -> intArrayOf(3, 36, 2, 37, 22)
            10 -> intArrayOf(4, 43, 1, 44, 26)
            else -> error("Unsupported version")
        }
        val (g1B, g1D, g2B, g2D, ecLen) = geom
        val totalBlocks = g1B + g2B
        val dataBlocks = Array(totalBlocks) { idx -> ByteArray(if (idx < g1B) g1D else g2D) }
        val eccBlocks = Array(totalBlocks) { ByteArray(ecLen) }

        var cursor = 0
        val maxData = maxOf(g1D, g2D)
        for (i in 0 until maxData) {
            for (b in 0 until totalBlocks) {
                if (i < dataBlocks[b].size) dataBlocks[b][i] = allCw[cursor++]
            }
        }
        for (i in 0 until ecLen) {
            for (b in 0 until totalBlocks) {
                eccBlocks[b][i] = allCw[cursor++]
            }
        }
        assertEquals("All codewords must be consumed", allCw.size, cursor)

        // Verify Reed-Solomon syndrome == 0 at all roots α^0..α^(ecLen-1) for EVERY block
        for (b in 0 until totalBlocks) {
            val fullBlock = dataBlocks[b] + eccBlocks[b]
            var root = 1
            for (r in 0 until ecLen) {
                var eval = 0
                for (coeff in fullBlock) {
                    eval = PrismQrCodeEncoder.gfMultiply(eval, root) xor (coeff.toInt() and 0xFF)
                }
                assertEquals("RS syndrome failed at block $b root $r", 0, eval)
                root = PrismQrCodeEncoder.gfMultiply(root, 0x02)
            }
        }

        // Concatenate data blocks and parse Byte mode segment
        val dataStream = ArrayList<Int>()
        for (block in dataBlocks) {
            for (byte in block) {
                val u = byte.toInt() and 0xFF
                for (shift in 7 downTo 0) dataStream.add((u ushr shift) and 1)
            }
        }
        var bitPos = 0
        fun readBits(n: Int): Int {
            var v = 0
            repeat(n) { v = (v shl 1) or dataStream[bitPos++] }
            return v
        }
        val mode = readBits(4)
        assertEquals("Byte mode indicator must be 0b0100", 0b0100, mode)
        val countBits = if (version <= 9) 8 else 16
        val byteLen = readBits(countBits)
        val decodedBytes = ByteArray(byteLen) { readBits(8).toByte() }
        return decodedBytes.decodeToString()
    }
}
