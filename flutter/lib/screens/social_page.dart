import 'dart:async';
import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import '../controller.dart';
import '../models.dart';
import '../services/api_client.dart';
import '../services/social.dart';

class SocialPage extends StatefulWidget {
  const SocialPage(this.controller, {super.key});
  final MusicController controller;
  @override
  State<SocialPage> createState() => _SocialPageState();
}

class _SocialPageState extends State<SocialPage> {
  MusicController get c => widget.controller;
  late final String scope;
  final nick = TextEditingController(), search = TextEditingController();
  String history = 'private', playlists = 'private';
  SocialData? home, person;
  bool busy = false;
  Timer? poll;
  bool get active => mounted && c.session?.scope == scope && c.signedIn;
  List<SocialData> rows(Object? value) =>
      (value as List? ?? []).cast<SocialData>();
  @override
  void initState() {
    super.initState();
    scope = c.session!.scope;
    c.addListener(checkAccount);
    run(() => reload(settings: true));
  }

  void checkAccount() {
    if (!active && mounted) {
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  @override
  void dispose() {
    c.removeListener(checkAccount);
    poll?.cancel();
    nick.dispose();
    search.dispose();
    super.dispose();
  }

  void message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  Future<void> run(Future<void> Function() task) async {
    if (busy || !active) return;
    setState(() => busy = true);
    try {
      await task();
    } catch (e) {
      if (active) {
        message(
          e is ApiException
              ? e.message
              : 'Не удалось выполнить действие. Проверьте соединение',
        );
      }
    } finally {
      if (active) setState(() => busy = false);
    }
  }

  Future<void> reload({bool settings = false}) async {
    final data = await c.api.request(socialPath);
    if (!active) return;
    if (settings || home == null) {
      nick.text = data['nick'] ?? '';
      history = data['history_access'] ?? 'private';
      playlists = data['playlists_access'] ?? 'private';
    } else if (home!['revision'] != data['revision']) {
      throw const ApiException('Настройки изменились. Нажмите обновить');
    }
    home = data;
    poll?.cancel();
    if (rows(
      data['tracks'],
    ).any((t) => ['queued', 'processing'].contains(t['status']))) {
      poll = Timer(const Duration(seconds: 5), () => run(() => reload()));
    }
  }

  Future<void> save() async {
    final body = c.socialData({
      'nick': nick.text.trim(),
      'revision': home!['revision'],
      'history_access': history,
      'playlists_access': playlists,
    });
    final data = await c.api.request(socialPath, method: 'PUT', body: body);
    if (!active) return;
    c.sharing.configure(scope, body, data['revision']);
    await c.save();
    if (!active) return;
    await reload(settings: true);
    if (active) message('Настройки сохранены');
  }

  Future<void> find(String raw) async {
    final name = raw.trim().replaceFirst(RegExp('^@'), '');
    person = null;
    if (!RegExp(r'^[a-zA-Zа-яА-ЯёЁ0-9_]{3,30}$').hasMatch(name)) {
      throw const ApiException('Введите ник полностью');
    }
    final data = await c.api.request(
      '$socialPath/people/${Uri.encodeComponent(name)}',
    );
    if (active) person = data;
  }

  Future<void> friend(SocialData user, String method) async {
    await c.api.request('$socialPath/friends/${user["id"]}', method: method);
    if (!active) return;
    person = null;
    await reload();
    if (active) await find(user['nick']);
  }

  Future<void> upload() async {
    final file = (await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['mp3', 'wav', 'flac', 'm4a', 'ogg', 'opus'],
    ))?.files.single;
    if (!mounted || file?.path == null || !active) return;
    var title = file!.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    var artist = home!['nick'] as String;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Свой трек'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: title,
                maxLength: 200,
                decoration: const InputDecoration(labelText: 'Название'),
                onChanged: (v) => title = v,
              ),
              TextFormField(
                initialValue: artist,
                maxLength: 200,
                decoration: const InputDecoration(labelText: 'Исполнитель'),
                onChanged: (v) => artist = v,
              ),
              const Text(
                'Загружай только свои записи или записи с разрешением автора. Трек останется закрытым до публикации.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Загрузить'),
          ),
        ],
      ),
    );
    if (ok != true || !active) return;
    if (title.trim().isEmpty) throw const ApiException('Укажите название');
    await c.api.uploadSong(file.path!, title.trim(), artist.trim());
    if (active) await reload();
  }

  Widget audience(String label, String current, ValueChanged<String> change) =>
      DropdownButtonFormField<String>(
        key: ValueKey('$label$current'),
        initialValue: current,
        decoration: InputDecoration(labelText: label),
        items: const [
          DropdownMenuItem(value: 'private', child: Text('Никто')),
          DropdownMenuItem(value: 'friends', child: Text('Только друзья')),
          DropdownMenuItem(value: 'all', child: Text('Все пользователи')),
        ],
        onChanged: (v) => setState(() => change(v!)),
      );
  Widget heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 24, bottom: 8),
    child: Text(text, style: Theme.of(context).textTheme.titleLarge),
  );
  Widget relation(SocialData user) {
    final state = user['state'];
    Widget action(String label, String method) => TextButton(
      onPressed: () => run(() => friend(user, method)),
      child: Text(label),
    );
    return Wrap(
      children: [
        if (state == 'none') action('Добавить в друзья', 'POST'),
        if (state == 'incoming') action('Принять', 'PUT'),
        if (state == 'incoming') action('Отклонить', 'DELETE'),
        if (state == 'outgoing') action('Отменить заявку', 'DELETE'),
        if (state == 'friends') action('Удалить из друзей', 'DELETE'),
      ],
    );
  }

  Widget song(SocialData item) => ListTile(
    title: Text(item['title']),
    subtitle: Text(item['artist'] ?? ''),
  );
  Widget profile(SocialData p) {
    final queue = [
      for (final t in rows(p['tracks']))
        if (t['published'] == true)
          Track(
            id: 'shared:$scope:${t["id"]}',
            remoteId: t['id'],
            title: t['title'],
            artist: t['artist'],
            source: '',
            kind: 'shared',
            scope: scope,
            durationMs: t['duration_ms'] ?? 0,
          ),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              title: Text('@${p["nick"]}'),
              trailing: IconButton(
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => person = null),
              ),
            ),
            relation(p),
            heading('Публикации'),
            if (queue.isEmpty) const Text('Нет опубликованных треков'),
            for (final t in queue)
              ListTile(
                leading: const Icon(Icons.play_circle),
                title: Text(t.title),
                subtitle: Text(t.artist),
                onTap: () => c.play(t, queue),
              ),
            if (p['history'] != null)
              ExpansionTile(
                title: const Text('История'),
                children: rows(p['history']).map(song).toList(),
              ),
            if (p['playlists'] != null)
              ExpansionTile(
                title: const Text('Плейлисты'),
                children: [
                  for (final list in rows(p['playlists']))
                    ExpansionTile(
                      title: Text(list['title']),
                      children: rows(list['songs']).map(song).toList(),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget publication(SocialData t) {
    final published = t['published'] == true;
    return ListTile(
      title: Text(t['title']),
      subtitle: Text(switch (t['status']) {
        'ready' => published ? 'Доступен всем пользователям' : 'Только я',
        'failed' => 'Ошибка обработки',
        _ => 'Обработка…',
      }),
      trailing: published || t['status'] == 'ready'
          ? TextButton(
              onPressed: () => run(() async {
                await c.api.request(
                  '$socialPath/tracks/${t["id"]}',
                  method: 'PUT',
                  body: {'published': !published},
                );
                if (active) await reload();
              }),
              child: Text(published ? 'Скрыть' : 'Опубликовать'),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Друзья и приватность'),
      actions: [
        IconButton(
          tooltip: 'Обновить',
          icon: const Icon(Icons.refresh),
          onPressed: () => run(() async {
            person = null;
            await reload(settings: true);
          }),
        ),
      ],
    ),
    body: SafeArea(
      child: AbsorbPointer(
        absorbing: busy,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (busy) const LinearProgressIndicator(),
            if (home == null && !busy)
              TextButton(
                onPressed: () => run(() => reload(settings: true)),
                child: const Text('Повторить'),
              ),
            if (home != null) ...[
              TextField(
                controller: nick,
                decoration: const InputDecoration(
                  labelText: 'Мой публичный ник',
                  prefixText: '@',
                  helperText: '3–30 букв, цифр или знаков _',
                ),
              ),
              heading('Кто видит мои данные'),
              audience('История прослушивания', history, (v) => history = v),
              audience('Плейлисты', playlists, (v) => playlists = v),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'После сохранения открытые разделы обновляются с этого устройства. Видны только названия и исполнители. До 200 прослушиваний, 200 плейлистов и 200 песен в каждом (до 900 всего).',
                ),
              ),
              FilledButton(
                onPressed: () => run(save),
                child: const Text('Сохранить'),
              ),
              if (home!['nick'] != null) ...[
                heading('Найти по нику'),
                TextField(
                  controller: search,
                  onSubmitted: (v) => run(() => find(v)),
                  decoration: InputDecoration(
                    prefixText: '@',
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.search),
                      onPressed: () => run(() => find(search.text)),
                    ),
                  ),
                ),
                if (person != null) profile(person!),
                heading('Друзья и заявки'),
                if (rows(home!['friends']).isEmpty)
                  const Text('Здесь появятся друзья и заявки'),
                for (final f in rows(home!['friends']))
                  ListTile(
                    title: Text('@${f["nick"]}'),
                    subtitle: Text(switch (f['state']) {
                      'incoming' => 'Входящая заявка',
                      'outgoing' => 'Заявка отправлена',
                      _ => 'В друзьях',
                    }),
                    onTap: () => run(() => find(f['nick'])),
                    trailing: const Icon(Icons.chevron_right),
                  ),
                heading('Мои треки'),
                const Text(
                  'Опубликованные треки могут слушать все пользователи WaveSound.',
                ),
                OutlinedButton.icon(
                  onPressed: () => run(upload),
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Загрузить свой трек'),
                ),
                for (final t in rows(home!['tracks'])) publication(t),
              ],
            ],
          ],
        ),
      ),
    ),
  );
}
