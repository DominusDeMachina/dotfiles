package local.protege.nvim;

import java.awt.event.ActionEvent;
import java.io.File;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import javax.swing.JOptionPane;
import javax.swing.SwingUtilities;
import org.protege.editor.owl.ui.action.ProtegeOWLAction;

public final class OpenSourceAction extends ProtegeOWLAction {
    // Protégé вызывает обработчик по требованию. При загрузке ресурсы не выделяем.
    public void initialise() {}

    // Реализуем обязательный обработчик выгрузки расширения.
    public void dispose() {}

    // Работаем только с локальными файлами и уточняем выбор при несохранённых правках.
    public void actionPerformed(ActionEvent event) {
        var manager = getOWLModelManager();
        URI uri = manager.getOntologyPhysicalURI(manager.getActiveOntology());
        if (uri == null || !"file".equalsIgnoreCase(uri.getScheme())) {
            message("Save the active ontology to a local file first.");
            return;
        }
        Path path = new File(uri).toPath();
        if (!Files.isRegularFile(path)) {
            message("Save the active ontology to a local file first.");
            return;
        }
        if (manager.isDirty(manager.getActiveOntology()) && JOptionPane.showConfirmDialog(
                getOWLWorkspace(), "This ontology has unsaved changes. Open the last saved file?",
                "Open in Neovim", JOptionPane.YES_NO_OPTION) != JOptionPane.YES_OPTION) return;
        Path helper = Path.of(System.getProperty("user.home"), ".config/nvim/scripts/protege/open_source.lua");
        // Дожидаемся ответа Neovim в фоновом потоке, не блокируя интерфейс Protégé.
        Thread worker = new Thread(() -> {
            try {
                Process process = new ProcessBuilder("/opt/homebrew/bin/nvim", "-l", helper.toString(), path.toString())
                        .redirectErrorStream(true).start();
                String output = new String(process.getInputStream().readAllBytes(), StandardCharsets.UTF_8);
                // Результат фоновой команды показываем в потоке событий Swing.
                if (process.waitFor() != 0) SwingUtilities.invokeLater(() -> message(output));
            } catch (Exception ex) {
                // Так же сообщаем об ошибке запуска процесса.
                SwingUtilities.invokeLater(() -> message(ex.toString()));
            }
        }, "Open ontology in Neovim");
        worker.setDaemon(true);
        worker.start();
    }

    // Привязываем диалог к окну редактора активной онтологии.
    private void message(String text) {
        JOptionPane.showMessageDialog(getOWLWorkspace(), text, "Open in Neovim", JOptionPane.INFORMATION_MESSAGE);
    }
}
