package cn.leo.lanremote

import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** Structure checks against Xiaomi's official HyperOS island guide
 * (dev.mi.com/xiaomihyperos/documentation/detail?pId=2131). */
class FocusNotificationParamTest {
    private val json = FocusNotificationParam.build("电视", "已连接")

    @Test
    fun `required top-level fields present`() {
        for (field in listOf(
            "\"param_v2\"", "\"protocol\":1", "\"business\"",
            "\"ticker\":\"电视 · 已连接\"", "\"tickerPic\":\"miui.focus.pic_remote\"",
            "\"aodTitle\":\"电视 · 已连接\"", "\"aodPic\":\"miui.focus.pic_remote\"",
            "\"updatable\":true", "\"filterWhenNoPermission\":false",
        )) assertTrue(json.contains(field), "missing $field in $json")
    }

    @Test
    fun `island uses param_island with big and small areas`() {
        assertTrue(json.contains("\"param_island\""))
        assertFalse(json.contains("\"island\":{"), "legacy island key must not return")
        assertTrue(json.contains("\"bigIslandArea\""))
        assertTrue(json.contains("\"imageTextInfoLeft\""))
        assertTrue(json.contains("\"smallIslandArea\""))
        assertTrue(json.contains("\"baseInfo\":{\"type\":2"))
    }

    @Test
    fun `never auto-expands into a floating banner`() {
        assertTrue(json.contains("\"islandFirstFloat\":false"))
        assertTrue(json.contains("\"enableFloat\":false"))
    }

    @Test
    fun `names are JSON-escaped`() {
        val escaped = FocusNotificationParam.build("客\"厅\\TV", "已连接")
        assertTrue(escaped.contains("客\\\"厅\\\\TV"))
    }
}
