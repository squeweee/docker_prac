const status = document.querySelector('#status');
const list = document.querySelector('#items');
const reload = document.querySelector('#reload');

async function loadItems() {
  reload.disabled = true;
  status.textContent = 'Загрузка записей…';
  try {
    const response = await fetch('/api/items', { cache: 'no-store' });
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const items = await response.json();
    list.replaceChildren(...items.map(item => {
      const row = document.createElement('li');
      // textContent не позволяет данным из БД превратиться в HTML.
      row.textContent = `${item.id}. ${item.name}`;
      return row;
    }));
    status.textContent = `Загружено записей: ${items.length}`;
  } catch (error) {
    list.replaceChildren();
    status.textContent = `Не удалось получить записи: ${error.message}. Повторите запрос.`;
  } finally {
    reload.disabled = false;
  }
}

reload.addEventListener('click', loadItems);
loadItems();
