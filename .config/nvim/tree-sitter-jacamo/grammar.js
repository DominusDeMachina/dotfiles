// Проекты JaCaMo 1.3.1 (.jcm). Первичный источник правил языка
// https://github.com/jacamo-lang/jacamo/blob/v1.3.1/src/main/javacc/JaCaMoProjectParser.jj
// В tree-sitter.json заданы имя jacamo, область source.jacamo, расширение jcm
// и запросы подсветки. Сгенерированные файлы в src/ обновляет tree-sitter generate.
// Во время набора разрешаем свободный порядок параметров. Точную проверку выполняет CheckJcm.

// Непустая последовательность элементов с запятыми, например аргументы вызова.
const separated = item => seq(item, repeat(seq(',', item)));

module.exports = grammar({
  // Имя грамматики совпадает с типом буфера и именем библиотеки парсера.
  name: 'jacamo',
  // Пробелы и комментарии допустимы между токенами.
  extras: $ => [/\s/, $.comment],
  // Распознавать ключевые слова только на границах идентификаторов.
  word: $ => $.identifier,

  rules: {
    // Проект начинается с mas, имени и необязательной секции импорта.
    source_file: $ => seq('mas', field('name', $.identifier),
      optional($.imports), $.project_body),
    // Перечислить подключаемые файлы после uses.
    imports: $ => seq('uses', separated($._source)),
    // Внутри проекта разрешены объявления сущностей, параметры и зависимости.
    project_body: $ => seq('{', repeat(choice(
      $.agent, $.workspace, $.institution, $.organisation,
      $.node, $.option, $.packages,
    )), '}'),

    // Для агента и путь к исходнику, и блок настроек необязательны.
    agent: $ => seq('agent', field('name', $.identifier),
      optional($.source), optional($.block)),
    // Именованное рабочее пространство содержит блок с артефактами.
    workspace: $ => seq('workspace', field('name', $.identifier), $.block),
    // Институт может ссылаться на отдельную спецификацию.
    institution: $ => seq('institution', field('name', $.identifier),
      optional($.source), $.block),
    // У организации после ссылки на спецификацию идёт блок групп и схем.
    organisation: $ => seq('organisation', field('name', $.identifier),
      optional($.source), $.block),
    // Двоеточие отделяет имя сущности от источника.
    source: $ => seq(':', $._source),
    // Допустим путь с кавычками или простое имя файла.
    _source: $ => choice($.string, $.filename),
    // Пониженный приоритет даёт ключевым словам преимущество при разборе.
    filename: _ => repeat1(token(prec(-1, /[a-zA-Z0-9_.$/-]+/))),

    // Вложенный блок определяет содержимое сущности и её параметры.
    block: $ => seq('{', repeat(choice(
      $.artifact, $.group, $.scheme, $.option, 'debug',
    )), '}'),
    // Артефакт связывает имя с классом, аргументами и необязательным блоком.
    artifact: $ => seq('artifact', field('name', $.identifier), ':',
      field('class', $.identifier), optional($.arguments), optional($.block)),
    // Именованная группа с типом и необязательными настройками.
    group: $ => seq('group', field('name', $.identifier), ':',
      field('type', $.identifier), optional($.block)),
    // Именованная схема с типом и необязательными настройками.
    scheme: $ => seq('scheme', field('name', $.identifier), ':',
      field('type', $.identifier), optional($.block)),
    // Для узла допустимы running, адрес после @ и номер порта.
    node: $ => seq('node', field('name', $.identifier), optional('running'),
      optional(seq('@', choice($.identifier, $.string, $.ip), optional(seq(':', $.number))))),
    // Выделить четыре числовые части IPv4. Диапазон проверяет внешний парсер.
    ip: _ => /\d+\.\d+\.\d+\.\d+/,
    // Зависимости записываются парами из идентификатора и строки.
    packages: $ => seq('uses', 'package', ':',
      repeat1(seq($.identifier, $.string, optional(',')))),

    // У одного параметра может быть несколько значений, в том числе на разных строках.
    option: $ => seq($.key, repeat1(seq($._value, optional(',')))),
    // Двоеточие отличает новый параметр от продолжения предыдущего.
    key: _ => /[a-z][a-zA-Z0-9_.-]*[ \t]*:/,
    // Значением служат путь, роль, ссылка или терм.
    _value: $ => choice($.path, $.role, $.reference, $._term),
    // Путь содержит разделитель, отличающий его от обычного идентификатора.
    path: _ => /[a-zA-Z0-9_.$]+[/-][a-zA-Z0-9_.$/-]*|[/][a-zA-Z0-9_.$/-]*/,
    // Роль связывает участника и группу через in.
    role: $ => seq($.identifier, 'in', $.identifier, optional($.location)),
    // Ссылка указывает имя или все объекты со звёздочкой и может задавать расположение.
    reference: $ => choice(
      seq($.namespace, choice($.identifier, '*'), optional($.location)),
      seq($.identifier, $.location), '*'),
    // Двойное двоеточие относится к пространству имён целиком.
    namespace: _ => /[a-z][a-zA-Z0-9_.]*[ \t]*::/,
    // Расположение объекта задаётся именем узла после @.
    location: $ => seq('@', $.identifier),

    // Объединить простые значения и составные термы AgentSpeak.
    _term: $ => choice($.literal, $.list, $.string, $.number, $.boolean),
    // Разрешить отрицание, аргументы и аннотации у именованного терма.
    literal: $ => prec.right(seq(optional('~'), field('name', $.identifier),
      optional($.arguments), optional(field('annotations', $.list)))),
    // Круглые скобки могут содержать пустой список аргументов.
    arguments: $ => seq('(', optional(separated($._term)), ')'),
    // Список допускает хвост за вертикальной чертой, включая вложенный список.
    list: $ => seq('[', optional(seq(separated($._term),
      optional(seq('|', choice($.identifier, $.list))))), ']'),
    // Имя или последовательность имён через точку, например полное имя класса.
    identifier: _ => /[a-zA-Z_][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)*/,
    // Логические константы получают отдельный тип узла.
    boolean: _ => choice('true', 'false'),
    // Число допускает знак, дробную часть и десятичную экспоненту.
    number: _ => /-?(\d+(\.\d+)?|\.\d+)([eE][+-]?\d+)?/,
    // Внутри кавычек сохранять пробелы, отдельно выделяя экранированные символы.
    string: $ => seq('"', repeat(choice(token.immediate(/[^"\\\r\n]+/), $.escape)), '"'),
    // После обратной косой черты читать следующий символ без пропуска пробелов.
    escape: _ => token.immediate(/\\./),
    // Однострочные и блочные комментарии имеют приоритет над путями.
    comment: _ => token(prec(2, choice(/\/\/[^\r\n]*/, /\/\*[^*]*\*+([^/*][^*]*\*+)*\//))),
  },
});
