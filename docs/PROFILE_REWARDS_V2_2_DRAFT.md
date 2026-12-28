# CASINO EMPIRE: спецификация профилей и матчевых наград v2.2

**Статус:** draft / unverified. Код по этой спецификации не запускался.

## Проверенные ограничения Roblox
- Callback UpdateAsync не может yield.
- Возврат nil из callback отменяет запись.
- При конкурентных записях callback может вызываться повторно.

## Архитектура
Игра → MatchService → MatchStore (match_<id>)
MatchService вызывает AddTicket у ProfileWriter.
ProfileWriter — единственный владелец изменений профиля.
MatchService — единственный владелец Match Record.
TicketReconciler читает Match Record и выполняет claim/remove через ProfileWriter.

Допущение MVP: при регистрации все участники находятся на сервере-хосте, и он владеет их lock.

## Структуры данных
Profile:
- schema=1, revision=0, epoch=0 (монотонно растёт), lastWriteId=""
- lock={owner="", leaseUntil=0} либо nil
- data={cash=0, pending={[matchId]={createdAt=0}}}

WriteRequest:
- kind=ACQUIRE|COMMIT|RELEASE
- writeId, owner, epoch, baseRevision
- newData только для COMMIT

MatchRecord:
- schema=1, matchId, hostId
- state=REGISTERING, revision=1
- createWriteId, lastWriteId
- roster задаётся при RUNNING
- rewards задаётся при FINAL
- createdAt, endedAt

owner и hostId — GUID сервера; writeId и matchId — GUID; userId в словарях — строка.

## Настройки
- Lease 180s
- Heartbeat/autosave 60s
- Margin 20s
- Min write gap 6s
- Reconciliation 60s
- Shutdown budget 25s
- Clock через os.time() и подменяемый интерфейс.

## ProfileWriter
Состояния LOADING → ACTIVE → CLOSING → CLOSED; из любого состояния возможен LOST.
Захват lock: UpdateAsync с одним writeId на всю попытку; неизвестная схема/повреждённые данные отклоняются; чужой действующий lock не перехватывается; при успехе epoch и revision увеличиваются.
Очередь сериализует мутации. Мутация синхронная и применяется к копии подтверждённого кэша. Следующая запись не начинается до исхода предыдущей.
Callback UpdateAsync не yield и не имеет внешних побочных эффектов. Проверяются owner, epoch, lease, revision и writeId.
Неизвестный результат повторяет тот же неизменяемый request. UNKNOWN не означает, что операция не выполнена.
Успех сообщается только после подтверждения возвращённого значения с нужным writeId.
PlayerRemoving: запрет новых мутаций, дождаться очереди, flush и RELEASE. Повторный close возвращает ту же операцию.
BindToClose: запрет новых матчей, параллельный close, ожидание в пределах бюджета.

## MatchService
Создание Match Record в REGISTERING подтверждается до выдачи билетов.
Каждый AddTicket идемпотентен для пары (matchId,userId).
Перед стартом регистрация закрывается; roster включает только подтверждённые билеты игроков, которые ещё присутствуют.
Старт: REGISTERING → RUNNING, roster записывается одной операцией. Матч начинается только после подтверждения.
Завершение: RUNNING → FINAL с rewards либо ABORTED без rewards.
Терминальные FINAL и ABORTED неизменяемы.
Разрешены только REGISTERING→RUNNING|ABORTED и RUNNING→FINAL|ABORTED.

## TicketReconciler
Запускается после захвата профиля, периодически и по сигналу после финала. Для одного профиля одновременно работает только одна сверка.
- REGISTERING: оставить билет.
- RUNNING, игрок в roster: оставить.
- RUNNING, игрок вне roster: удалить.
- FINAL с наградой: claim.
- FINAL без награды: удалить.
- ABORTED: удалить.
- Отсутствующий record, ошибка чтения или неизвестная схема: оставить билет и повторить позже.
Claim атомарно начисляет награду и удаляет pending ticket одной мутацией.
Поздний билет после ABORTED/исключения из roster удаляется при следующей сверке без награды.

## Ошибки и восстановление
- Ошибка до применения: повтор того же request.
- Запись применена, ответ потерян: повтор обнаруживает writeId.
- Lock занят: backoff, затем отказ входа.
- Lock потерян/истёк: LOST, кэш сбрасывается.
- Сервер упал: новый захват после lease; неподтверждённые изменения могут потеряться.
- Ошибка чтения Match Record: билет сохраняется.
- UNKNOWN перехода матча: повторяется тот же request; другой переход не отправляется.
- При приближении профиля к лимиту размера новый билет отклоняется и создаётся alert.

## Тесты, заявленные спецификацией
20 сценариев: конкурентные commits; два захвата; повтор callback; потерянные ответы ACQUIRE/COMMIT/RELEASE/claim; takeover и fencing; lease boundary; часы серверов; поздний AddTicket; двойная сверка; недоступный record; терминальные состояния; чужой host; выход во время регистрации/после старта; PlayerRemoving+BindToClose; shutdown при зависшем DataStore.
Тесты на реальном DataStore нужны отдельно в тестовом experience.

## Нерешённые вопросы
1. Кто завершает брошенные матчи после падения хоста?
2. Отменять ли незавершённые матчи в BindToClose?
3. Получает ли награду игрок, вышедший после старта?
4. Разрешены ли участники на разных серверах?
5. Максимум билетов и срок хранения Match Record?
6. Разрешённые валюты и предельные суммы наград?

## Ограничения прототипа
- MatchService, MatchStore и TicketReconciler в данном кодовом прототипе не реализованы.
- Код ProfileWriter/DataStoreAdapter/ProfileService и fake-тесты не запускались.
- Прототип не содержит миграций, полноценного бюджета DataStore и долговременного opId-реестра критических игровых операций.
- Значения конфигурации являются гипотезами, а не гарантиями Roblox.
