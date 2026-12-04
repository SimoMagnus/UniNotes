import 'package:flutter_test/flutter_test.dart';
import 'package:university_notes/core/catalog/contribute.dart';
import 'package:university_notes/models/course.dart';

void main() {
  test('la segnalazione dei libri apre una mail precompilata all\'assistenza',
      () {
    final url = contributionMailUrl(
      kind: ContributionKind.books,
      course: const Course(name: 'Analisi matematica I'),
    );
    expect(url.scheme, 'mailto');
    expect(url.path, kSupportEmail);
    final q = url.query;
    // spazi come %20, non «+», che i programmi di posta non decodificano
    expect(q, isNot(contains('+')));
    final params = Uri.splitQueryString(q);
    expect(params['subject'], 'Libri mancanti: Analisi matematica I');
    expect(params['body'], contains('- Insegnamento: Analisi matematica I'));
    expect(params['body'], contains('Fonte:'));
    expect(url.toString(), isNot(contains('github.com')));
  });
}
