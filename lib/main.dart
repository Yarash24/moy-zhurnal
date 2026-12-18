import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Db.instance.database;
  runApp(const MyJournalApp());
}

class MyJournalApp extends StatefulWidget {
  const MyJournalApp({super.key});
  @override
  State<MyJournalApp> createState() => _MyJournalAppState();
}

class _MyJournalAppState extends State<MyJournalApp> {
  ThemeMode mode = ThemeMode.system;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getString('theme') ?? 'system';
    if (!mounted) return;
    setState(() => mode = value == 'light'
        ? ThemeMode.light
        : value == 'dark'
            ? ThemeMode.dark
            : ThemeMode.system);
  }

  Future<void> _set(ThemeMode value) async {
    setState(() => mode = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('theme', value == ThemeMode.light
        ? 'light'
        : value == ThemeMode.dark
            ? 'dark'
            : 'system');
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'Мой журнал',
        themeMode: mode,
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2767A8)),
        ),
        darkTheme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF80B7F0),
            brightness: Brightness.dark,
          ),
        ),
        home: Home(mode: mode, onMode: _set),
      );
}

class Db {
  Db._();
  static final instance = Db._();
  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dir = await getDatabasesPath();
    _database = await openDatabase(
      p.join(dir, 'my_journal.db'),
      version: 2,
      onCreate: (db, version) async {
        await db.execute('CREATE TABLE classes(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL)');
        await db.execute('CREATE TABLE subjects(id INTEGER PRIMARY KEY AUTOINCREMENT,name TEXT NOT NULL)');
        await db.execute('CREATE TABLE students(id INTEGER PRIMARY KEY AUTOINCREMENT,class_id INTEGER NOT NULL,name TEXT NOT NULL)');
        await db.execute('CREATE TABLE lessons(id INTEGER PRIMARY KEY AUTOINCREMENT,class_id INTEGER NOT NULL,subject_id INTEGER NOT NULL,date TEXT NOT NULL,covered TEXT,homework TEXT,next_topic TEXT,notes TEXT)');
        await db.execute('CREATE TABLE grades(id INTEGER PRIMARY KEY AUTOINCREMENT,student_id INTEGER NOT NULL,lesson_id INTEGER NOT NULL,value INTEGER NOT NULL,UNIQUE(student_id,lesson_id))');
        await db.execute('CREATE INDEX idx_students_class ON students(class_id)');
        await db.execute('CREATE INDEX idx_lessons_class_subject_date ON lessons(class_id,subject_id,date)');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('CREATE INDEX IF NOT EXISTS idx_students_class ON students(class_id)');
          await db.execute('CREATE INDEX IF NOT EXISTS idx_lessons_class_subject_date ON lessons(class_id,subject_id,date)');
        }
      },
    );
    return _database!;
  }

  Future<List<Map<String, Object?>>> all(String table,
      {String? where, List<Object?>? args, String order = 'id DESC'}) async =>
      (await database).query(table, where: where, whereArgs: args, orderBy: order);

  Future<int> add(String table, Map<String, Object?> values) async =>
      (await database).insert(table, values);

  Future<int> edit(String table, int id, Map<String, Object?> values) async =>
      (await database).update(table, values, where: 'id=?', whereArgs: [id]);

  Future<void> deleteClass(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      final students = await txn.query('students', columns: ['id'], where: 'class_id=?', whereArgs: [id]);
      final lessons = await txn.query('lessons', columns: ['id'], where: 'class_id=?', whereArgs: [id]);
      for (final student in students) {
        await txn.delete('grades', where: 'student_id=?', whereArgs: [student['id']]);
      }
      for (final lesson in lessons) {
        await txn.delete('grades', where: 'lesson_id=?', whereArgs: [lesson['id']]);
      }
      await txn.delete('students', where: 'class_id=?', whereArgs: [id]);
      await txn.delete('lessons', where: 'class_id=?', whereArgs: [id]);
      await txn.delete('classes', where: 'id=?', whereArgs: [id]);
    });
  }

  Future<void> deleteStudent(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('grades', where: 'student_id=?', whereArgs: [id]);
      await txn.delete('students', where: 'id=?', whereArgs: [id]);
    });
  }

  Future<void> deleteLesson(int id) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('grades', where: 'lesson_id=?', whereArgs: [id]);
      await txn.delete('lessons', where: 'id=?', whereArgs: [id]);
    });
  }

  Future<void> grade(int student, int lesson, int? value) async {
    final db = await database;
    if (value == null) {
      await db.delete('grades', where: 'student_id=? AND lesson_id=?', whereArgs: [student, lesson]);
    } else {
      await db.insert('grades', {'student_id': student, 'lesson_id': lesson, 'value': value},
          conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<List<Map<String, Object?>>> lessonList() async => (await database).rawQuery('''
    SELECT lessons.*, classes.name AS class_name, subjects.name AS subject_name
    FROM lessons
    LEFT JOIN classes ON classes.id=lessons.class_id
    LEFT JOIN subjects ON subjects.id=lessons.subject_id
    ORDER BY lessons.date DESC, lessons.id DESC
  ''');

  Future<Map<String, dynamic>> backupData() async {
    final db = await database;
    final result = <String, dynamic>{'format': 'my_journal_backup', 'version': 1, 'created_at': DateTime.now().toIso8601String()};
    for (final table in ['classes', 'subjects', 'students', 'lessons', 'grades']) {
      result[table] = await db.query(table);
    }
    return result;
  }

  Future<void> restoreData(Map<String, dynamic> data) async {
    if (data['format'] != 'my_journal_backup') throw const FormatException('Это не резервная копия приложения «Мой журнал».');
    const tables = ['classes', 'subjects', 'students', 'lessons', 'grades'];
    for (final table in tables) {
      if (data[table] is! List) throw FormatException('В резервной копии отсутствует раздел: $table');
    }
    final db = await database;
    await db.transaction((txn) async {
      for (final table in ['grades', 'lessons', 'students', 'subjects', 'classes']) {
        await txn.delete(table);
      }
      for (final table in tables) {
        for (final row in (data[table] as List)) {
          if (row is! Map) continue;
          await txn.insert(table, Map<String, Object?>.from(row));
        }
      }
    });
  }

  Future<String> exportCsv() async {
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT classes.name AS class_name, subjects.name AS subject_name,
      students.name AS student_name, lessons.date, grades.value,
      lessons.covered, lessons.homework, lessons.next_topic, lessons.notes
      FROM grades
      JOIN students ON students.id=grades.student_id
      JOIN lessons ON lessons.id=grades.lesson_id
      JOIN classes ON classes.id=lessons.class_id
      JOIN subjects ON subjects.id=lessons.subject_id
      ORDER BY classes.name, subjects.name, students.name, lessons.date
    ''');
    String cell(Object? value) => '"${(value ?? '').toString().replaceAll('"', '""')}"';
    final lines = <String>['Класс;Предмет;ФИО ученика;Дата;Оценка;Что прошли;Домашнее задание;Следующий урок;Заметки'];
    for (final row in rows) {
      lines.add([
        row['class_name'], row['subject_name'], row['student_name'],
        row['date'] == null ? '' : DateFormat('dd.MM.yyyy').format(DateTime.parse(row['date'] as String)),
        row['value'], row['covered'], row['homework'], row['next_topic'], row['notes']
      ].map(cell).join(';'));
    }
    final dir = await getTemporaryDirectory();
    final file = File(p.join(dir.path, 'Moy_Zhurnal_export.csv'));
    await file.writeAsString('\uFEFF${lines.join('\n')}', encoding: utf8);
    return file.path;
  }
}

class Home extends StatefulWidget {
  final ThemeMode mode;
  final ValueChanged<ThemeMode> onMode;
  const Home({super.key, required this.mode, required this.onMode});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  int tab = 0, refresh = 0;
  int? selectedClass;
  String selectedClassName = '';
  void reload() => setState(() => refresh++);

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      ClassesTab(refresh: refresh, onOpen: (id, name) => setState(() { selectedClass = id; selectedClassName = name; tab = 2; })),
      GradebookTab(refresh: refresh),
      StudentsTab(refresh: refresh, selectedClass: selectedClass, onSelectClass: (id) => setState(() => selectedClass = id), onChanged: reload),
      LessonsTab(refresh: refresh, onChanged: reload),
      SettingsTab(mode: widget.mode, onMode: widget.onMode, onRestored: reload),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(['Мои классы', 'Оценки', selectedClassName.isEmpty ? 'Ученики' : 'Ученики · $selectedClassName', 'Уроки', 'Настройки'][tab])),
      body: IndexedStack(index: tab, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (value) => setState(() => tab = value),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.groups_outlined), selectedIcon: Icon(Icons.groups), label: 'Классы'),
          NavigationDestination(icon: Icon(Icons.grade_outlined), selectedIcon: Icon(Icons.grade), label: 'Оценки'),
          NavigationDestination(icon: Icon(Icons.people_outline), selectedIcon: Icon(Icons.people), label: 'Ученики'),
          NavigationDestination(icon: Icon(Icons.menu_book_outlined), selectedIcon: Icon(Icons.menu_book), label: 'Уроки'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Настройки'),
        ],
      ),
      floatingActionButton: tab == 0
          ? FloatingActionButton.extended(onPressed: () async { final name = await ask(context, 'Добавить класс', 'Например, 5А'); if (name != null && name.isNotEmpty) { await Db.instance.add('classes', {'name': name}); reload(); } }, icon: const Icon(Icons.add), label: const Text('Добавить класс'))
          : tab == 2
              ? FloatingActionButton.extended(onPressed: () async {
                  var classId = selectedClass;
                  final classes = await Db.instance.all('classes', order: 'name');
                  if (classId == null || !classes.any((e) => e['id'] == classId)) {
                    if (classes.isEmpty) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Сначала создайте класс'))); return; }
                    classId = classes.first['id'] as int;
                    if (mounted) setState(() => selectedClass = classId);
                  }
                  final name = await ask(context, 'Добавить ученика', 'ФИО ученика');
                  if (name != null && name.isNotEmpty) { await Db.instance.add('students', {'class_id': classId, 'name': name}); reload(); }
                }, icon: const Icon(Icons.person_add), label: const Text('Добавить ученика'))
              : tab == 3
                  ? FloatingActionButton.extended(onPressed: () async { await showDialog(context: context, builder: (_) => NewLessonDialog(onSaved: reload)); }, icon: const Icon(Icons.add), label: const Text('Добавить урок'))
                  : null,
    );
  }
}

class ClassesTab extends StatelessWidget {
  final int refresh;
  final void Function(int, String) onOpen;
  const ClassesTab({super.key, required this.refresh, required this.onOpen});
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: Db.instance.all('classes', order: 'name COLLATE NOCASE'),
    key: ValueKey(refresh),
    builder: (context, snapshot) {
      if (!snapshot.hasData) return const Loader();
      final classes = snapshot.data!;
      if (classes.isEmpty) return const Empty(icon: Icons.groups, title: 'Классов пока нет', subtitle: 'Добавьте свой первый класс кнопкой внизу.');
      return ListView(padding: const EdgeInsets.all(12), children: classes.map((item) => Card(child: ListTile(
        leading: const CircleAvatar(child: Icon(Icons.class_)),
        title: Text(item['name'] as String),
        subtitle: const Text('Открыть журнал класса'),
        trailing: PopupMenuButton<String>(onSelected: (value) async {
          if (value == 'rename') {
            final name = await ask(context, 'Изменить класс', 'Название класса', initial: item['name'] as String);
            if (name != null && name.isNotEmpty) await Db.instance.edit('classes', item['id'] as int, {'name': name});
          } else if (value == 'delete') {
            final yes = await confirm(context, 'Удалить класс?', 'Ученики, уроки и оценки этого класса тоже будут удалены.');
            if (yes) await Db.instance.deleteClass(item['id'] as int);
          }
          (context as Element).markNeedsBuild();
        }, itemBuilder: (_) => const [PopupMenuItem(value: 'rename', child: Text('Переименовать')), PopupMenuItem(value: 'delete', child: Text('Удалить класс'))]),
        onTap: () => onOpen(item['id'] as int, item['name'] as String),
      ))).toList());
    },
  );
}

class StudentsTab extends StatelessWidget {
  final int refresh;
  final int? selectedClass;
  final ValueChanged<int> onSelectClass;
  final VoidCallback onChanged;
  const StudentsTab({super.key, required this.refresh, required this.selectedClass, required this.onSelectClass, required this.onChanged});
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: Db.instance.all('classes', order: 'name'),
    key: ValueKey('classes-$refresh'),
    builder: (context, cs) {
      if (!cs.hasData) return const Loader();
      final classes = cs.data!;
      if (classes.isEmpty) return const Empty(icon: Icons.people, title: 'Сначала создайте класс', subtitle: 'Перейдите во вкладку «Классы».');
      final current = classes.any((e) => e['id'] == selectedClass) ? selectedClass! : classes.first['id'] as int;
      return Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: DropdownButtonFormField<int>(value: current, decoration: const InputDecoration(labelText: 'Класс', border: OutlineInputBorder()), items: classes.map((e) => DropdownMenuItem(value: e['id'] as int, child: Text(e['name'] as String))).toList(), onChanged: (v) { if (v != null) onSelectClass(v); })),
        Expanded(child: FutureBuilder(
          future: Db.instance.all('students', where: 'class_id=?', args: [current], order: 'name COLLATE NOCASE'),
          key: ValueKey('$refresh-$current'),
          builder: (context, snapshot) {
            if (!snapshot.hasData) return const Loader();
            final students = snapshot.data!;
            if (students.isEmpty) return const Empty(icon: Icons.person_add_alt, title: 'В этом классе пока нет учеников', subtitle: 'Добавьте ФИО учеников кнопкой внизу.');
            return ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: students.map((student) => Card(child: ListTile(
              leading: const CircleAvatar(child: Icon(Icons.person_outline)), title: Text(student['name'] as String),
              trailing: PopupMenuButton<String>(onSelected: (value) async {
                if (value == 'delete') {
                  final yes = await confirm(context, 'Удалить ученика?', 'Оценки этого ученика также будут удалены.');
                  if (yes) await Db.instance.deleteStudent(student['id'] as int);
                } else {
                  final name = await ask(context, 'Изменить ФИО', 'ФИО ученика', initial: student['name'] as String);
                  if (name != null && name.isNotEmpty) await Db.instance.edit('students', student['id'] as int, {'name': name});
                }
                onChanged();
              }, itemBuilder: (_) => const [PopupMenuItem(value: 'edit', child: Text('Изменить ФИО')), PopupMenuItem(value: 'delete', child: Text('Удалить ученика'))]),
            ))).toList());
          },
        )),
      ]);
    },
  );
}

class GradebookTab extends StatefulWidget {
  final int refresh;
  const GradebookTab({super.key, required this.refresh});
  @override
  State<GradebookTab> createState() => _GradebookTabState();
}

class _GradebookTabState extends State<GradebookTab> {
  int? classId, subjectId;
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: Future.wait([Db.instance.all('classes', order: 'name'), Db.instance.all('subjects', order: 'name')]),
    key: ValueKey(widget.refresh),
    builder: (context, snapshot) {
      if (!snapshot.hasData) return const Loader();
      final classes = snapshot.data![0];
      final subjects = snapshot.data![1];
      if (classes.isEmpty) return const Empty(icon: Icons.grade, title: 'Пока нет классов', subtitle: 'Сначала создайте класс и добавьте учеников.');
      final cid = classes.any((e) => e['id'] == classId) ? classId! : classes.first['id'] as int;
      final sid = subjects.isEmpty ? null : (subjects.any((e) => e['id'] == subjectId) ? subjectId : subjects.first['id'] as int);
      return Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(12, 12, 12, 4), child: Row(children: [
          Expanded(child: DropdownButtonFormField<int>(value: cid, isExpanded: true, decoration: const InputDecoration(labelText: 'Класс', border: OutlineInputBorder()), items: classes.map((e) => DropdownMenuItem(value: e['id'] as int, child: Text(e['name'] as String))).toList(), onChanged: (v) => setState(() => classId = v))),
          const SizedBox(width: 8),
          Expanded(child: DropdownButtonFormField<int?>(value: sid, isExpanded: true, decoration: const InputDecoration(labelText: 'Предмет', border: OutlineInputBorder()), items: subjects.map((e) => DropdownMenuItem<int?>(value: e['id'] as int, child: Text(e['name'] as String))).toList(), onChanged: (v) => setState(() => subjectId = v))),
        ])),
        Expanded(child: sid == null ? const Empty(icon: Icons.menu_book, title: 'Пока нет предметов', subtitle: 'Добавьте первый урок, чтобы создать предмет.') : _GradeTable(classId: cid, subjectId: sid, refresh: widget.refresh)),
      ]);
    },
  );
}

class _GradeTable extends StatelessWidget {
  final int classId, subjectId, refresh;
  const _GradeTable({required this.classId, required this.subjectId, required this.refresh});
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _load(),
    key: ValueKey('$classId-$subjectId-$refresh'),
    builder: (context, snapshot) {
      if (!snapshot.hasData) return const Loader();
      final data = snapshot.data!;
      final students = data['students'] as List<Map<String, Object?>>;
      final lessons = data['lessons'] as List<Map<String, Object?>>;
      final grades = data['grades'] as Map<String, int>;
      if (students.isEmpty) return const Empty(icon: Icons.people, title: 'Нет учеников', subtitle: 'Добавьте учеников во вкладке «Ученики».');
      if (lessons.isEmpty) return const Empty(icon: Icons.event_note, title: 'Нет уроков по этому предмету', subtitle: 'Добавьте урок во вкладке «Уроки».');
      final averages = <int, double>{};
      for (final student in students) {
        final values = lessons.map((lesson) => grades['${student['id']}_${lesson['id']}']).whereType<int>().toList();
        averages[student['id'] as int] = values.isEmpty ? 0 : values.reduce((a, b) => a + b) / values.length;
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text('Оценки по датам · средний балл', style: Theme.of(context).textTheme.titleSmall)),
        Expanded(child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: SingleChildScrollView(child: DataTable(
          headingRowHeight: 54, dataRowMinHeight: 48, dataRowMaxHeight: 64,
          columns: [const DataColumn(label: Text('Ученик')), ...lessons.map((lesson) => DataColumn(label: SizedBox(width: 58, child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [Text(DateFormat('dd.MM').format(DateTime.parse(lesson['date'] as String))), Text('№${lesson['id']}', style: Theme.of(context).textTheme.labelSmall)])))), const DataColumn(label: Text('Средний'))],
          rows: students.map((student) {
            final studentId = student['id'] as int;
            return DataRow(cells: [
              DataCell(SizedBox(width: 150, child: Text(student['name'] as String, maxLines: 2, overflow: TextOverflow.ellipsis))),
              ...lessons.map((lesson) {
                final lessonId = lesson['id'] as int;
                final value = grades['${studentId}_$lessonId'];
                return DataCell(InkWell(onTap: () async {
                  final selected = await showGradePicker(context, value);
                  if (selected == -1) return;
                  await Db.instance.grade(studentId, lessonId, selected == -2 ? null : selected);
                  (context as Element).markNeedsBuild();
                }, child: Container(width: 40, height: 36, alignment: Alignment.center, decoration: BoxDecoration(color: value == null ? null : Theme.of(context).colorScheme.primaryContainer, borderRadius: BorderRadius.circular(8)), child: Text(value?.toString() ?? '—', style: const TextStyle(fontWeight: FontWeight.w600)))));
              }),
              DataCell(Text(averages[studentId] == 0 ? '—' : averages[studentId]!.toStringAsFixed(2), style: const TextStyle(fontWeight: FontWeight.bold))),
            ]);
          }).toList(),
        )))),
        Padding(padding: const EdgeInsets.all(12), child: Text('Нажмите на ячейку, чтобы поставить или изменить оценку. Прочерк — оценки нет.', style: Theme.of(context).textTheme.bodySmall)),
      ]);
    },
  );

  Future<Map<String, dynamic>> _load() async {
    final students = await Db.instance.all('students', where: 'class_id=?', args: [classId], order: 'name COLLATE NOCASE');
    final lessons = await (await Db.instance.database).query('lessons', where: 'class_id=? AND subject_id=?', whereArgs: [classId, subjectId], orderBy: 'date ASC, id ASC');
    final gradesRows = await (await Db.instance.database).rawQuery('''SELECT grades.student_id, grades.lesson_id, grades.value FROM grades JOIN lessons ON lessons.id=grades.lesson_id WHERE lessons.class_id=? AND lessons.subject_id=?''', [classId, subjectId]);
    final grades = <String, int>{};
    for (final row in gradesRows) { grades['${row['student_id']}_${row['lesson_id']}'] = row['value'] as int; }
    return {'students': students, 'lessons': lessons, 'grades': grades};
  }
}

Future<int> showGradePicker(BuildContext context, int? current) async {
  return await showDialog<int>(context: context, builder: (ctx) => SimpleDialog(title: const Text('Оценка'), children: [
    ...[2, 3, 4, 5].map((v) => SimpleDialogOption(onPressed: () => Navigator.pop(ctx, v), child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('$v', style: const TextStyle(fontSize: 20))))),
    SimpleDialogOption(onPressed: () => Navigator.pop(ctx, -2), child: const Text('Удалить оценку')),
    SimpleDialogOption(onPressed: () => Navigator.pop(ctx, -1), child: const Text('Отмена')),
  ])) ?? -1;
}

class LessonsTab extends StatelessWidget {
  final int refresh;
  final VoidCallback onChanged;
  const LessonsTab({super.key, required this.refresh, required this.onChanged});
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: Db.instance.lessonList(), key: ValueKey(refresh),
    builder: (context, snapshot) {
      if (!snapshot.hasData) return const Loader();
      final lessons = snapshot.data!;
      if (lessons.isEmpty) return const Empty(icon: Icons.event_note, title: 'Уроков пока нет', subtitle: 'Добавьте дату, тему, домашнее задание и оценки.');
      return ListView(padding: const EdgeInsets.all(12), children: lessons.map((lesson) => Card(child: ListTile(
        leading: const Icon(Icons.calendar_today),
        title: Text(DateFormat('dd.MM.yyyy').format(DateTime.parse(lesson['date'] as String))),
        subtitle: Text('${lesson['class_name'] ?? ''} · ${lesson['subject_name'] ?? ''}\n${lesson['covered'] ?? 'Тема не указана'}', maxLines: 3, overflow: TextOverflow.ellipsis),
        isThreeLine: true, trailing: const Icon(Icons.chevron_right),
        onTap: () async { await showDialog(context: context, builder: (_) => LessonDetailsDialog(lesson: lesson, onChanged: onChanged)); },
      ))).toList());
    },
  );
}

class NewLessonDialog extends StatefulWidget {
  final VoidCallback onSaved;
  const NewLessonDialog({super.key, required this.onSaved});
  @override
  State<NewLessonDialog> createState() => _NewLessonDialogState();
}

class _NewLessonDialogState extends State<NewLessonDialog> {
  List<Map<String, Object?>> classes = [], subjects = [];
  int? classId, subjectId;
  DateTime date = DateTime.now();
  final subjectNew = TextEditingController(), covered = TextEditingController(), homework = TextEditingController(), next = TextEditingController(), notes = TextEditingController();
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    classes = await Db.instance.all('classes', order: 'name');
    subjects = await Db.instance.all('subjects', order: 'name');
    if (mounted) setState(() { classId = classes.isEmpty ? null : classes.first['id'] as int; subjectId = subjects.isEmpty ? null : subjects.first['id'] as int; });
  }
  @override
  void dispose() { subjectNew.dispose(); covered.dispose(); homework.dispose(); next.dispose(); notes.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Новый урок'),
    content: SizedBox(width: 440, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      if (classes.isEmpty) const Text('Сначала создайте класс.') else DropdownButtonFormField<int>(value: classId, decoration: const InputDecoration(labelText: 'Класс'), items: classes.map((e) => DropdownMenuItem(value: e['id'] as int, child: Text(e['name'] as String))).toList(), onChanged: (v) => setState(() => classId = v)),
      if (subjects.isNotEmpty) DropdownButtonFormField<int>(value: subjectId, decoration: const InputDecoration(labelText: 'Предмет'), items: subjects.map((e) => DropdownMenuItem(value: e['id'] as int, child: Text(e['name'] as String))).toList(), onChanged: (v) => setState(() => subjectId = v)),
      TextField(controller: subjectNew, decoration: const InputDecoration(labelText: 'Или введите новый предмет')),
      ListTile(contentPadding: EdgeInsets.zero, title: const Text('Дата урока'), subtitle: Text(DateFormat('dd.MM.yyyy').format(date)), trailing: const Icon(Icons.calendar_month), onTap: () async { final d = await showDatePicker(context: context, initialDate: date, firstDate: DateTime(2000), lastDate: DateTime(2100)); if (d != null) setState(() => date = d); }),
      TextField(controller: covered, decoration: const InputDecoration(labelText: 'Что прошли сегодня?'), maxLines: 2),
      TextField(controller: homework, decoration: const InputDecoration(labelText: 'Домашнее задание'), maxLines: 2),
      TextField(controller: next, decoration: const InputDecoration(labelText: 'Что будет на следующем уроке?'), maxLines: 2),
      TextField(controller: notes, decoration: const InputDecoration(labelText: 'Заметки'), maxLines: 2),
    ]))),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')), FilledButton(onPressed: () async {
      if (classId == null) return;
      var sid = subjectId;
      if (subjectNew.text.trim().isNotEmpty) sid = await Db.instance.add('subjects', {'name': subjectNew.text.trim()});
      if (sid == null) return;
      await Db.instance.add('lessons', {'class_id': classId, 'subject_id': sid, 'date': date.toIso8601String(), 'covered': covered.text.trim(), 'homework': homework.text.trim(), 'next_topic': next.text.trim(), 'notes': notes.text.trim()});
      if (context.mounted) Navigator.pop(context);
      widget.onSaved();
    }, child: const Text('Сохранить'))],
  );
}

class LessonDetailsDialog extends StatefulWidget {
  final Map<String, Object?> lesson;
  final VoidCallback onChanged;
  const LessonDetailsDialog({super.key, required this.lesson, required this.onChanged});
  @override
  State<LessonDetailsDialog> createState() => _LessonDetailsDialogState();
}

class _LessonDetailsDialogState extends State<LessonDetailsDialog> {
  List<Map<String, Object?>> students = [], grades = [];
  final Map<int, int?> selected = {};
  @override
  void initState() { super.initState(); _load(); }
  Future<void> _load() async {
    students = await Db.instance.all('students', where: 'class_id=?', args: [widget.lesson['class_id']], order: 'name COLLATE NOCASE');
    grades = await Db.instance.all('grades', where: 'lesson_id=?', args: [widget.lesson['id']]);
    for (final grade in grades) { selected[grade['student_id'] as int] = grade['value'] as int; }
    if (mounted) setState(() {});
  }
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('Урок · ${DateFormat('dd.MM.yyyy').format(DateTime.parse(widget.lesson['date'] as String))}'),
    content: SizedBox(width: 460, child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      _info('Что прошли', widget.lesson['covered']), _info('Домашнее задание', widget.lesson['homework']), _info('Следующий урок', widget.lesson['next_topic']), _info('Заметки', widget.lesson['notes']),
      const Divider(), const Text('Оценки учеников', style: TextStyle(fontWeight: FontWeight.bold)),
      if (students.isEmpty) const Text('В этом классе пока нет учеников.'),
      ...students.map((student) { final id = student['id'] as int; return Row(children: [Expanded(child: Text(student['name'] as String)), DropdownButton<int?>(value: selected[id], hint: const Text('—'), items: [const DropdownMenuItem<int?>(value: null, child: Text('—')), ...[2, 3, 4, 5].map((v) => DropdownMenuItem<int?>(value: v, child: Text('$v')))], onChanged: (value) async { setState(() => selected[id] = value); await Db.instance.grade(id, widget.lesson['id'] as int, value); widget.onChanged(); })]); }),
    ]))),
    actions: [TextButton(onPressed: () async {
      await showDialog(context: context, builder: (_) => EditLessonDialog(lesson: widget.lesson, onSaved: widget.onChanged));
      if (context.mounted) Navigator.pop(context);
    }, child: const Text('Изменить урок')), TextButton(onPressed: () async {
      final yes = await confirm(context, 'Удалить урок?', 'Вместе с уроком будут удалены оценки за эту дату.');
      if (yes) { await Db.instance.deleteLesson(widget.lesson['id'] as int); widget.onChanged(); if (context.mounted) Navigator.pop(context); }
    }, child: const Text('Удалить')), FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Готово'))],
  );
  Widget _info(String title, Object? value) => Padding(padding: const EdgeInsets.only(bottom: 10), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: const TextStyle(fontWeight: FontWeight.bold)), Text((value as String?)?.isNotEmpty == true ? value as String : 'Не заполнено')]));
}

class EditLessonDialog extends StatefulWidget {
  final Map<String, Object?> lesson;
  final VoidCallback onSaved;
  const EditLessonDialog({super.key, required this.lesson, required this.onSaved});
  @override
  State<EditLessonDialog> createState() => _EditLessonDialogState();
}
class _EditLessonDialogState extends State<EditLessonDialog> {
  late DateTime date;
  late final TextEditingController covered, homework, next, notes;
  @override
  void initState() {
    super.initState();
    date = DateTime.parse(widget.lesson['date'] as String);
    covered = TextEditingController(text: widget.lesson['covered'] as String? ?? '');
    homework = TextEditingController(text: widget.lesson['homework'] as String? ?? '');
    next = TextEditingController(text: widget.lesson['next_topic'] as String? ?? '');
    notes = TextEditingController(text: widget.lesson['notes'] as String? ?? '');
  }
  @override
  void dispose() { covered.dispose(); homework.dispose(); next.dispose(); notes.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => AlertDialog(title: const Text('Изменить урок'), content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
    ListTile(title: const Text('Дата урока'), subtitle: Text(DateFormat('dd.MM.yyyy').format(date)), trailing: const Icon(Icons.calendar_month), onTap: () async { final value = await showDatePicker(context: context, initialDate: date, firstDate: DateTime(2000), lastDate: DateTime(2100)); if (value != null) setState(() => date = value); }),
    TextField(controller: covered, decoration: const InputDecoration(labelText: 'Что прошли?'), maxLines: 2), TextField(controller: homework, decoration: const InputDecoration(labelText: 'Домашнее задание'), maxLines: 2), TextField(controller: next, decoration: const InputDecoration(labelText: 'Следующий урок'), maxLines: 2), TextField(controller: notes, decoration: const InputDecoration(labelText: 'Заметки'), maxLines: 2),
  ]))), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')), FilledButton(onPressed: () async {
    await Db.instance.edit('lessons', widget.lesson['id'] as int, {'date': date.toIso8601String(), 'covered': covered.text.trim(), 'homework': homework.text.trim(), 'next_topic': next.text.trim(), 'notes': notes.text.trim()});
    if (context.mounted) Navigator.pop(context); widget.onSaved();
  }, child: const Text('Сохранить'))]);
}

class SettingsTab extends StatelessWidget {
  final ThemeMode mode;
  final ValueChanged<ThemeMode> onMode;
  final VoidCallback onRestored;
  const SettingsTab({super.key, required this.mode, required this.onMode, required this.onRestored});
  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.all(16), children: [
    Text('Оформление', style: Theme.of(context).textTheme.titleLarge), const SizedBox(height: 8),
    Card(child: Column(children: [_choice(context, 'Как на устройстве', ThemeMode.system), _choice(context, 'Светлая тема', ThemeMode.light), _choice(context, 'Тёмная тема', ThemeMode.dark)])),
    const SizedBox(height: 16), Text('Резервная копия и экспорт', style: Theme.of(context).textTheme.titleLarge),
    Card(child: Column(children: [
      ListTile(leading: const Icon(Icons.backup_outlined), title: const Text('Создать резервную копию'), subtitle: const Text('Сохранить классы, учеников, уроки и оценки в файл'), onTap: () => _backup(context)),
      const Divider(height: 1),
      ListTile(leading: const Icon(Icons.restore), title: const Text('Восстановить из копии'), subtitle: const Text('Заменить текущие записи данными из резервной копии'), onTap: () => _restore(context)),
      const Divider(height: 1),
      ListTile(leading: const Icon(Icons.table_view_outlined), title: const Text('Экспорт оценок в CSV'), subtitle: const Text('Файл можно открыть в Excel или таблицах'), onTap: () => _csv(context)),
    ])),
    const SizedBox(height: 16), const ListTile(leading: Icon(Icons.storage_outlined), title: Text('Локальное хранение'), subtitle: Text('Записи хранятся в базе данных на этом устройстве. Регулярно создавайте резервную копию, особенно перед сменой телефона.')),
    const ListTile(leading: Icon(Icons.privacy_tip_outlined), title: Text('Конфиденциальность'), subtitle: Text('Не передавайте файлы журнала посторонним. Для реальных ФИО и оценок учеников проверьте законное основание обработки и правила школы.')),
    const ListTile(leading: Icon(Icons.info_outline), title: Text('Мой журнал · MVP 1.1')),
  ]);
  Widget _choice(BuildContext context, String title, ThemeMode value) => RadioListTile<ThemeMode>(title: Text(title), value: value, groupValue: mode, onChanged: (v) { if (v != null) onMode(v); });

  Future<void> _backup(BuildContext context) async {
    try {
      final json = const JsonEncoder.withIndent('  ').convert(await Db.instance.backupData());
      final dir = await getTemporaryDirectory();
      final file = File(p.join(dir.path, 'Moy_Zhurnal_backup_${DateFormat('yyyyMMdd_HHmm').format(DateTime.now())}.json'));
      await file.writeAsString(json, encoding: utf8);
      await Share.shareXFiles([XFile(file.path)], text: 'Резервная копия приложения «Мой журнал»');
    } catch (e) { if (context.mounted) _message(context, 'Не удалось создать копию: $e'); }
  }

  Future<void> _restore(BuildContext context) async {
    final yes = await confirm(context, 'Восстановить журнал?', 'Текущие классы, ученики, уроки и оценки будут заменены данными из выбранной копии. Сначала рекомендуется создать резервную копию текущих данных.');
    if (!yes) return;
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: ['json'], withData: true);
      if (result == null || result.files.single.bytes == null) return;
      final data = jsonDecode(utf8.decode(result.files.single.bytes!)) as Map<String, dynamic>;
      await Db.instance.restoreData(data);
      onRestored();
      if (context.mounted) _message(context, 'Резервная копия восстановлена.');
    } catch (e) { if (context.mounted) _message(context, 'Не удалось восстановить копию: $e'); }
  }

  Future<void> _csv(BuildContext context) async {
    try {
      final path = await Db.instance.exportCsv();
      await Share.shareXFiles([XFile(path)], text: 'Экспорт оценок — Мой журнал');
    } catch (e) { if (context.mounted) _message(context, 'Не удалось подготовить файл: $e'); }
  }

  void _message(BuildContext context, String value) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(value)));
}

class Loader extends StatelessWidget { const Loader({super.key}); @override Widget build(BuildContext context) => const Center(child: CircularProgressIndicator()); }
class Empty extends StatelessWidget {
  final IconData icon; final String title, subtitle;
  const Empty({super.key, required this.icon, required this.title, required this.subtitle});
  @override Widget build(BuildContext context) => Center(child: Padding(padding: const EdgeInsets.all(30), child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(icon, size: 54, color: Theme.of(context).colorScheme.primary), const SizedBox(height: 14), Text(title, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center), const SizedBox(height: 8), Text(subtitle, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium)])));
}

Future<String?> ask(BuildContext context, String title, String hint, {String initial = ''}) async {
  final controller = TextEditingController(text: initial);
  final result = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(title: Text(title), content: TextField(controller: controller, autofocus: true, decoration: InputDecoration(hintText: hint), textCapitalization: TextCapitalization.words), actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Отмена')), FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Сохранить'))]));
  controller.dispose();
  return result;
}

Future<bool> confirm(BuildContext context, String title, String message) async => await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(title: Text(title), content: Text(message), actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Продолжить'))])) ?? false;
