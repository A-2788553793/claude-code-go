package dev.claudecodego

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NodeDescriptorTest {
    private val button = NodeDescriptor("app:id/send", "android.widget.Button", "com.example", "Send", "", 100, 1000, 300, 1100)
    @Test fun movedNodeWithSameIdentityIsFound() {
        // An animation shifted the button by 40px: still the same widget.
        assertTrue(button.score("app:id/send", "android.widget.Button", "com.example", "Send", "", 100, 1040, 300, 1140) > 0)
    }
    @Test fun closerCandidateWins() {
        val near = button.score("app:id/send", "android.widget.Button", "com.example", "Send", "", 100, 1000, 300, 1100)
        val far = button.score("app:id/send", "android.widget.Button", "com.example", "Send", "", 100, 2000, 300, 2100)
        assertTrue(near > far)
    }
    @Test fun differentWidgetIsRejected() {
        assertEquals(0, button.score("app:id/send", "android.widget.Button", "com.example", "Delete", "", 100, 1000, 300, 1100))
        assertEquals(0, button.score("app:id/other", "android.widget.Button", "com.example", "Send", "", 100, 1000, 300, 1100))
        assertEquals(0, button.score("app:id/send", "android.widget.TextView", "com.example", "Send", "", 100, 1000, 300, 1100))
        assertEquals(0, button.score("app:id/send", "android.widget.Button", "com.other", "Send", "", 100, 1000, 300, 1100))
    }
    @Test fun anonymousNodeMustStayInPlace() {
        val anonymous = NodeDescriptor("", "android.view.View", "com.example", "", "", 0, 0, 100, 100)
        assertTrue(anonymous.score("", "android.view.View", "com.example", "", "", 10, 10, 110, 110) > 0)
        assertEquals(0, anonymous.score("", "android.view.View", "com.example", "", "", 500, 500, 600, 600))
    }
}
