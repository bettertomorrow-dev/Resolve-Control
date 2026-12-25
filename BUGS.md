# Баги Resolve Control

## MIDI Mapper: ⌘C и ⌘V в подписи сигнала

- Статус: стандартные команды Edit добавлены; нужна ручная проверка сочетаний в открытом окне.
- Воспроизведение: начать запись, получить MIDI-сигнал, выделить текст в поле подписи и попробовать ⌘C и ⌘V. Сочетания не срабатывают; копирование и вставка через контекстное меню работают.
- Ожидание: стандартные сочетания macOS работают в полях подписи во время и после записи и не останавливают захват.
- При исправлении проверить стандартное меню Edit и маршрутизацию действий к активному полю. Проверить обе команды на одной строке и между двумя строками, пока приходят новые события.

## MIDI Mapper: Заголовок группы сохранённых сигналов

- Статус: отложенная доработка; не блокирует запись.
- Если у записи нет общего названия, заголовком группы становится первая подписанная строка. Например, «Left jog, rotate right» стоит над группой, в которой есть также Cue и Play.
- Ожидание: показывать явно заданное имя группы или нейтральный заголовок, например дату и время записи. Не менять существующие подписи и записи JSON.

## JSON mapping release candidate

- Verify MIDI input selection and reconnect with two physical controllers
  using the same display name.
- Route more than one selected input in the native bridge.
- Compare a local legacy mapping copy against the original on physical hardware.
- Verify Accessibility and shortcut delivery on a copied Resolve timeline.
