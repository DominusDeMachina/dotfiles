import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.regex.Pattern;
import jacamo.project.parser.JaCaMoProjectParser;
import jacamo.project.parser.ParseException;
import jacamo.project.parser.Token;
import jacamo.project.parser.TokenMgrError;

// Мост между EFM и штатным парсером JaCaMo из установленного JAR.
public class CheckJcm {
    // Читаем текущий буфер из stdin в UTF-8. Пути проекта считаем от рабочего каталога.
    public static void main(String[] args) throws Exception {
        try {
            var parser = new JaCaMoProjectParser(System.in, StandardCharsets.UTF_8.name());
            parser.parse(Path.of("").toAbsolutePath().toString());
        } catch (ParseException error) {
            // EFM ожидает номер строки, столбец и однострочное описание ошибки.
            Token next = error.currentToken.next;
            String message = error.getMessage().strip().lines().findFirst().orElse("Syntax error");
            System.out.printf("%d:%d: %s%n", Math.max(1, next.beginLine), Math.max(1, next.beginColumn), message);
            System.exit(1);
        } catch (TokenMgrError error) {
            // Для лексической ошибки координаты доступны только в тексте сообщения.
            var match = Pattern.compile("line (\\d+), column (\\d+)").matcher(error.getMessage());
            boolean located = match.find();
            System.out.printf("%s:%s: %s%n", located ? match.group(1) : "1",
                    located ? match.group(2) : "1", error.getMessage());
            System.exit(1);
        }
    }
}
