// JaCaMo project files (.jcm), based on the 1.3.1 language.
// https://github.com/jacamo-lang/jacamo/blob/v1.3.1/src/main/javacc/JaCaMoProjectParser.jj
// Be permissive about whitespace and option ordering while editing.
// CheckJcm handles validation, including context-specific option names.
const separated = item => seq(item, repeat(seq(',', item)));

module.exports = grammar({
  name: 'jacamo',
  extras: $ => [/\s/, $.comment],
  word: $ => $.identifier,

  rules: {
    source_file: $ => seq('mas', field('name', $.identifier),
      optional($.imports), $.project_body),
    imports: $ => seq('uses', separated($._source)),
    project_body: $ => seq('{', repeat(choice(
      $.agent, $.workspace, $.institution, $.organisation,
      $.node, $.option, $.packages,
    )), '}'),

    agent: $ => seq('agent', field('name', $.identifier),
      optional($.source), optional($.block)),
    workspace: $ => seq('workspace', field('name', $.identifier), $.block),
    institution: $ => seq('institution', field('name', $.identifier),
      optional($.source), $.block),
    organisation: $ => seq('organisation', field('name', $.identifier),
      optional($.source), $.block),
    source: $ => seq(':', $._source),
    _source: $ => choice($.string, $.filename),
    filename: _ => repeat1(token(prec(-1, /[a-zA-Z0-9_.$/-]+/))),

    block: $ => seq('{', repeat(choice(
      $.artifact, $.group, $.scheme, $.option, 'debug',
    )), '}'),
    artifact: $ => seq('artifact', field('name', $.identifier), ':',
      field('class', $.identifier), optional($.arguments), optional($.block)),
    group: $ => seq('group', field('name', $.identifier), ':',
      field('type', $.identifier), optional($.block)),
    scheme: $ => seq('scheme', field('name', $.identifier), ':',
      field('type', $.identifier), optional($.block)),
    node: $ => seq('node', field('name', $.identifier), optional('running'),
      optional(seq('@', choice($.identifier, $.string, $.ip), optional(seq(':', $.number))))),
    ip: _ => /\d+\.\d+\.\d+\.\d+/,
    packages: $ => seq('uses', 'package', ':',
      repeat1(seq($.identifier, $.string, optional(',')))),

    // The colon distinguishes custom option names from unquoted values
    // on continuation lines. A namespace prefix consumes both colons.
    option: $ => seq($.key, repeat1(seq($._value, optional(',')))),
    key: _ => /[a-z][a-zA-Z0-9_.-]*[ \t]*:/,
    _value: $ => choice($.path, $.role, $.reference, $._term),
    path: _ => /[a-zA-Z0-9_.$]+[/-][a-zA-Z0-9_.$/-]*|[/][a-zA-Z0-9_.$/-]*/,
    role: $ => seq($.identifier, 'in', $.identifier, optional($.location)),
    reference: $ => choice(
      seq($.namespace, choice($.identifier, '*'), optional($.location)),
      seq($.identifier, $.location), '*'),
    namespace: _ => /[a-z][a-zA-Z0-9_.]*[ \t]*::/,
    location: $ => seq('@', $.identifier),

    _term: $ => choice($.literal, $.list, $.string, $.number, $.boolean),
    literal: $ => prec.right(seq(optional('~'), field('name', $.identifier),
      optional($.arguments), optional(field('annotations', $.list)))),
    arguments: $ => seq('(', optional(separated($._term)), ')'),
    list: $ => seq('[', optional(seq(separated($._term),
      optional(seq('|', choice($.identifier, $.list))))), ']'),
    identifier: _ => /[a-zA-Z_][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)*/,
    boolean: _ => choice('true', 'false'),
    number: _ => /-?(\d+(\.\d+)?|\.\d+)([eE][+-]?\d+)?/,
    string: $ => seq('"', repeat(choice(token.immediate(/[^"\\\r\n]+/), $.escape)), '"'),
    escape: _ => token.immediate(/\\./),
    comment: _ => token(prec(2, choice(/\/\/[^\r\n]*/, /\/\*[^*]*\*+([^/*][^*]*\*+)*\//))),
  },
});
