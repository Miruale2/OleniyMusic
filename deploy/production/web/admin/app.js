'use strict';
// No tokens in URLs, cookies, localStorage, analytics or console logs.
let token = '', account = null, offset = 0;
const $ = id => document.getElementById(id);
function text(tag, value) { const n = document.createElement(tag); n.textContent = value; return n; }
function setStatus(value) { $('status').textContent = value; }
async function api(path, method = 'GET', body) {
  const response = await fetch(path, {
    method, credentials: 'omit', redirect: 'error', cache: 'no-store',
    headers: { 'Content-Type': 'application/json', ...(token ? {Authorization: `Bearer ${token}`} : {}) },
    ...(body === undefined ? {} : {body: JSON.stringify(body)})
  });
  const data = await response.json();
  if (!response.ok) {
    if (response.status === 401) { token = ''; account = null; $('panel').hidden = true; $('login').hidden = false; }
    throw new Error(data.detail || `HTTP ${response.status}`);
  }
  return data;
}
function action(label, fn, danger = false) {
  const b = text('button', label); b.type = 'button'; if (danger) b.className = 'danger';
  b.addEventListener('click', () => run(fn, b)); return b;
}
async function run(fn, button) {
  if (button) button.disabled = true;
  try { setStatus('Выполняется…'); await fn(); setStatus('Готово'); }
  catch (e) { setStatus(e.message); }
  finally { if (button) button.disabled = false; }
}
function input(form, label, value, type = 'text') {
  const wrapper = text('label', label), field = document.createElement('input');
  field.type = type; field.value = value; field.autocomplete = type === 'password' ? 'new-password' : 'off';
  wrapper.append(field); form.append(wrapper); return field;
}
async function users() {
  const data = await api(`/api/admin/users?limit=50&offset=${offset}&q=${encodeURIComponent($('query').value)}`);
  $('users').replaceChildren(text('h2', 'Пользователи'));
  $('more').disabled = data.items.length < 50;
  for (const user of data.items) {
    const row = text('article', ''); row.append(text('h2', user.display_name));
    row.append(text('small', `${user.id} · ${user.role}${user.email ? ` · ${user.email}` : ''}${user.disabled ? ' · заблокирован' : ''}`));
    row.append(action('Репорт', async () => { $('target').value = user.id; $('reason').focus(); }));
    if (user.role === 'user') row.append(action('Повысить до младшего админа', async () => { await api(`/api/admin/users/${user.id}/role`, 'PUT', {role:'junior_admin'}); await users(); }));
    if (account.role === 'admin') {
      row.append(action('Аккаунт и треки', () => detail(user.id)));
      if (user.role !== 'admin') {
        if (user.role === 'junior_admin') row.append(action('Понизить до пользователя', async () => {
          if (!confirm(`Снять права младшего администратора у ${user.display_name}?`)) return;
          await api(`/api/admin/users/${user.id}/role`, 'PUT', {role:'user'}); await users();
        }));
        row.append(action('Назначить администратором', async () => {
          if (!confirm(`Выдать ${user.display_name} полные права администратора? Другие администраторы защищены от удаления и понижения.`)) return;
          await api(`/api/admin/users/${user.id}/role`, 'PUT', {role:'admin'}); await users();
        }));
        row.append(action(user.disabled ? 'Разблокировать' : 'Заблокировать', async () => {
          await api(`/api/admin/users/${user.id}`, 'PATCH', {disabled:!user.disabled}); await users();
        }));
        row.append(action('Удалить аккаунт полностью', () => removeAccount(user), true));
      }
      else row.append(text('small', 'Администратор: удаление и понижение запрещены.'));
    }
    $('users').append(row);
  }
}
async function removeAccount(user) {
  if (user.role === 'admin') throw new Error('Администратора нельзя удалить');
  if (!confirm(`Безвозвратно удалить аккаунт ${user.display_name}, его библиотеку и сессии?`)) return;
  await api(`/api/admin/users/${user.id}`, 'DELETE');
  $('detail').hidden = true;
  $('detail').replaceChildren();
  $('results').replaceChildren();
  await users();
}
async function detail(id) {
  const user = await api(`/api/admin/users/${id}`);
  const section = $('detail'); section.hidden = false; section.replaceChildren(text('h2', `Аккаунт: ${user.display_name}`));
  const form = document.createElement('form');
  const name = input(form, 'Имя', user.display_name), email = input(form, 'Email', user.email, 'email');
  const theme = input(form, 'Тема: google/cyberpunk/amoled/forest', user.settings?.theme || 'google');
  const bitrate = input(form, 'Предпочитаемый битрейт: 64/96/128/160/192 (не перекодирует файлы)', String(user.settings?.audio_bitrate || 96), 'number');
  form.append(action('Сохранить', async () => {
    await api(`/api/admin/users/${id}`, 'PATCH', {display_name:name.value, email:email.value, settings:{theme:theme.value, audio_bitrate:Number(bitrate.value)}});
    await users();
  }));
  section.append(form);
  const reset = document.createElement('form'), password = input(reset, 'Новый пароль (12–128 символов)', '', 'password');
  reset.append(action('Сменить пароль и отозвать сессии', async () => {
    await api(`/api/admin/users/${id}/password`, 'PUT', {password:password.value}); password.value = '';
  }, true));
  section.append(reset, action('Треки пользователя', async () => tracks(id, 0)));
  if (user.role !== 'admin') {
    if (user.role === 'junior_admin') section.append(action('Понизить до пользователя', async () => {
      if (!confirm(`Снять права младшего администратора у ${user.display_name}?`)) return;
      await api(`/api/admin/users/${id}/role`, 'PUT', {role:'user'});
      await detail(id); await users();
    }));
    section.append(action('Удалить аккаунт полностью', () => removeAccount(user), true));
  }
  else section.append(text('small', 'Администратор: удаление и понижение запрещены.'));
  section.scrollIntoView({behavior:'smooth'});
}
async function tracks(id, page) {
  const data = await api(`/api/admin/users/${id}/tracks?limit=50&offset=${page}`);
  $('results').replaceChildren(text('h2', `Треки · ${data.total}`));
  for (const track of data.items) {
    const form = document.createElement('form');
    const title = input(form, 'Название', track.title), artist = input(form, 'Исполнитель', track.artist), album = input(form, 'Альбом', track.album);
    form.append(action('Сохранить метаданные', async () => {
      await api(`/api/admin/tracks/${track.id}`, 'PATCH', {title:title.value, artist:artist.value, album:album.value});
    }), action('Удалить трек', async () => {
      if (confirm(`Удалить ${track.title}?`)) { await api(`/api/admin/tracks/${track.id}`, 'DELETE'); await tracks(id, page); }
    }, true));
    $('results').append(form);
  }
  if (page + 50 < data.total) $('results').append(action('Следующие треки', () => tracks(id,page+50)));
}
$('login').addEventListener('submit', e => { e.preventDefault(); run(async () => {
  const data = await api('/api/auth/login', 'POST', {email:$('email').value, password:$('password').value});
  $('password').value = '';
  if (!['admin','junior_admin'].includes(data.user.role)) {
    token = data.token; await api('/api/auth/logout','POST'); token = '';
    throw new Error('У аккаунта нет прав модерации');
  }
  token = data.token; account = data.user; $('identity').textContent = `${account.display_name} · ${account.role}`;
  $('panel').hidden = false; $('login').hidden = true;
  $('reports').hidden = $('audit').hidden = account.role !== 'admin'; offset = 0; await users();
}); });
$('logout').addEventListener('click', () => run(async () => {
  try { await api('/api/auth/logout','POST'); } finally { token = ''; account = null; $('panel').hidden = true; $('login').hidden = false; $('users').replaceChildren(); $('results').replaceChildren(); $('detail').replaceChildren(); }
}));
$('find').addEventListener('submit', e => { e.preventDefault(); offset = 0; run(users); });
$('refresh').addEventListener('click', () => { offset = 0; run(users); });
$('more').addEventListener('click', () => { offset += 50; run(users); });
$('report').addEventListener('submit', e => { e.preventDefault(); run(async () => {
  await api('/api/moderation/reports','POST',{user_id:$('target').value,reason:$('reason').value}); $('reason').value = '';
}); });
$('reports').addEventListener('click', () => run(async () => {
  const data = await api('/api/admin/reports?limit=200'); $('results').replaceChildren(text('h2','Репорты'));
  for (const report of data.items) {
    const row = text('article',''); row.append(text('p',`${report.target_id || 'Удалённый аккаунт'} · ${report.status}`),text('p',report.reason));
    for (const value of ['resolved','dismissed']) row.append(action(value === 'resolved' ? 'Рассмотрен' : 'Отклонить',async () => {
      const resolution = prompt('Решение администратора:'); if (resolution === null) return;
      await api(`/api/admin/reports/${report.id}`,'PATCH',{status:value,resolution}); row.append(text('p',`Решение: ${value}`));
    }));
    $('results').append(row);
  }
}));
$('audit').addEventListener('click', () => run(async () => {
  const data = await api('/api/admin/audit?limit=200'); $('results').replaceChildren(text('h2','Журнал действий'));
  for (const entry of data.items) $('results').append(text('pre',JSON.stringify(entry,null,2)));
}));
