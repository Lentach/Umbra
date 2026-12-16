// Throwaway cross-check of scripts/messaging-metrics.mjs with the real Dart parser.
// dart --packages=frontend/.dart_tool/package_config.json .planning/messaging-refactor/tools/ast_members.dart <repo>
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';

void main(List<String> args) {
  final root = args[0];
  const mainPath = 'frontend/lib/providers/messaging_provider.dart';
  final mainUnit = parseFile(path: File('$root/$mainPath').absolute.path, featureSet: _fs()).unit;
  final files = <String>[mainPath];
  for (final d in mainUnit.directives.whereType<PartDirective>()) {
    files.add('frontend/lib/providers/${d.uri.stringValue}');
  }
  final fields = <String>[];
  final public = <String>{};
  final libraryVars = <String>[];
  var testing = 0;
  for (final f in files) {
    final unit = parseFile(path: File('$root/$f').absolute.path, featureSet: _fs()).unit;
    for (final decl in unit.declarations) {
      if (decl is TopLevelVariableDeclaration) {
        if (!decl.variables.isConst) {
          for (final v in decl.variables.variables) libraryVars.add(v.name.lexeme);
        }
        continue;
      }
      List<ClassMember>? members;
      var isClass = false;
      var reachable = false;
      var owner = '';
      if (decl is ClassDeclaration && decl.name.lexeme == 'MessagingProvider') {
        members = decl.members; isClass = true; reachable = true; owner = 'MessagingProvider';
      } else if (decl is ExtensionDeclaration) {
        final on = decl.onClause?.extendedType.toSource();
        if (on == 'MessagingProvider') {
          members = decl.members;
          owner = decl.name?.lexeme ?? '';
          reachable = owner.isNotEmpty && !owner.startsWith('_');
        }
      }
      if (members == null) continue;
      for (final m in members) {
        final meta = m.metadata.map((a) => a.name.name).toSet();
        final names = <String>[];
        if (m is FieldDeclaration) {
          for (final v in m.fields.variables) {
            names.add(v.name.lexeme);
            if (!m.fields.isConst) {
              if (isClass) { fields.add(v.name.lexeme); } else { libraryVars.add('$owner.${v.name.lexeme}'); }
            }
          }
        } else if (m is MethodDeclaration) {
          names.add(m.isOperator ? 'operator${m.name.lexeme}' : m.name.lexeme);
        } else if (m is ConstructorDeclaration) {
          continue;
        }
        if (meta.contains('override')) continue;
        if (meta.contains('visibleForTesting')) testing++;
        if (reachable) public.addAll(names.where((n) => !n.startsWith('_')));
      }
    }
  }
  stdout.writeln(jsonEncode({
    'fields': fields,
    'publicNames': public.toList()..sort(),
    'libraryVarNames': libraryVars,
    'visibleForTesting': testing,
  }));
}

FeatureSet _fs() => FeatureSet.latestLanguageVersion();
