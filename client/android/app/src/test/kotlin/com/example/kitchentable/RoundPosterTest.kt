package com.example.kitchentable

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RoundPosterTest {
    @Test fun excludesBlackFramesAndBrightCornersOutsideCircle() {
        val pixels = IntArray(16 * 16) { 0xff070707.toInt() }
        assertFalse(hasVisibleCenter(pixels, 16))
        pixels[0] = -1
        pixels[15] = -1
        assertFalse(hasVisibleCenter(pixels, 16))
        for (y in 5..10) for (x in 5..10) pixels[y * 16 + x] = 0xff00cdcd.toInt()
        assertTrue(hasVisibleCenter(pixels, 16))
    }
}
