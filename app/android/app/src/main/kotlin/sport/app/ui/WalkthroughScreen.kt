package sport.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import sport.app.support.Sharing
import sport.app.support.ShellWalkthrough
import sport.app.support.WalkthroughStore
import sport.kernel.CheckVerdict
import sport.kernel.Checklist
import sport.kernel.ChecklistEntry

@Composable
fun WalkthroughScreen(store: WalkthroughStore) {
    val context = LocalContext.current
    var entries by remember { mutableStateOf(store.load()) }

    fun update(id: String, change: (ChecklistEntry) -> ChecklistEntry) {
        entries = entries + (id to change(entries[id] ?: ChecklistEntry()))
        store.save(entries)
    }

    val summary = Checklist.summarize(ShellWalkthrough.items, entries)
    PageColumn {
        InfoCard(
            "怎么做",
            "照着每一条在手机上操作一遍，然后选“通过”或“不通过”。不通过的请在备注里写看到了什么。结果会自动保存，可以分几次做完。",
        )
        for (item in ShellWalkthrough.items) {
            val entry = entries[item.id] ?: ChecklistEntry()
            InfoCard(item.title, item.expect) {
                Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    VerdictButton("通过", entry.verdict == CheckVerdict.PASS, Modifier.weight(1f)) {
                        update(item.id) { it.copy(verdict = if (it.verdict == CheckVerdict.PASS) CheckVerdict.UNSET else CheckVerdict.PASS) }
                    }
                    VerdictButton("不通过", entry.verdict == CheckVerdict.FAIL, Modifier.weight(1f)) {
                        update(item.id) { it.copy(verdict = if (it.verdict == CheckVerdict.FAIL) CheckVerdict.UNSET else CheckVerdict.FAIL) }
                    }
                }
                OutlinedTextField(
                    value = entry.note,
                    onValueChange = { text -> update(item.id) { it.copy(note = text) } },
                    label = { Text("备注（${item.title}）") },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
        InfoCard("进度", "共 ${summary.total} 条，通过 ${summary.passed}，不通过 ${summary.failed}，未做 ${summary.unset}。") {
            if (summary.allPassed) Text("全部通过。", style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.primary)
        }
        PrimaryButton("分享走查报告") { Sharing.shareFile(context, store.writeReport(entries)) }
        SecondaryButton("复制摘要") { Sharing.copy(context, "界面走查", store.summary(entries)) }
    }
}

/** 选中的一项用实心按钮，另一项用描边按钮。朗读时会报出“已选中”。 */
@Composable
private fun VerdictButton(text: String, isSelected: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val m = modifier.heightIn(min = 48.dp).semantics { selected = isSelected }
    if (isSelected) Button(onClick = onClick, modifier = m) { Text(text) }
    else OutlinedButton(onClick = onClick, modifier = m) { Text(text) }
}
