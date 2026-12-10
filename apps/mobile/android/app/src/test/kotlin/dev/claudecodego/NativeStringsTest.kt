package dev.claudecodego

import org.junit.Assert.assertEquals
import org.junit.Test

class NativeStringsTest {
    @Test fun chineseIsDefaultAndEnglishIsSelectable() {
        assertEquals("Claude Code 正在运行", NativeStrings.forLanguage("zh", NativeStrings.RUNTIME_RUNNING))
        assertEquals("Claude Code is running", NativeStrings.forLanguage("en", NativeStrings.RUNTIME_RUNNING))
        assertEquals("Claude Code 正在运行", NativeStrings.forLanguage("unexpected", NativeStrings.RUNTIME_RUNNING))
        assertEquals("停止", NativeStrings.forLanguage("zh", NativeStrings.STOP))
        assertEquals("Cancel", NativeStrings.forLanguage("en", NativeStrings.CANCEL))
    }
}
