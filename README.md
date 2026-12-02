# ai-api-testing

API-регресія публічного [Swagger Petstore v3](https://petstore3.swagger.io/), побудована за його OpenAPI-специфікацією:
https://petstore3.swagger.io/api/v3/openapi.json

## Що всередині

`collections/petstore-collection.json` — Postman Collection v2.1, повний життєвий цикл тварини:

| # | Запит | Ендпоінт | Очікуваний статус (за специфікацією) |
|---|---|---|---|
| 1 | Create pet | `POST /pet` | 200 Successful operation |
| 2 | Get pet | `GET /pet/{petId}` | 200 successful operation |
| 3 | Update pet | `PUT /pet` | 200 Successful operation |
| 4 | Get updated pet | `GET /pet/{petId}` | 200, зміни збережено |
| 5 | Delete pet | `DELETE /pet/{petId}` | 200 Pet deleted |
| 6 | Verify deletion | `GET /pet/{petId}` | 404 Pet not found |

**Що перевіряє кожен запит:**
- **Статус** — код відповіді, задокументований у специфікації.
- **Схема** — тіло відповідає схемі `Pet`: обов'язкові `name` і `photoUrls`, правильні типи, `status` з enum `available | pending | sold`.
- **Узгодженість даних** — `id` дорівнює згенерованому `petId`. `name`, `status`, `category`, `photoUrls`, `tags` збігаються з тим, що відправлено. Після оновлення повторний GET підтверджує, що зміни справді збережено, а не просто повернуто у відповіді.

**Дані без хардкоду.** `petId` генерується в pre-request запиту «Create pet» (`Date.now() * 1000 + random`, безпечно для int64 і JS). Ім'я, категорія, теги й URL фото утворюються з нього ж.

**Прибирання за собою:**
- Якщо Create / Get / Update падає, прогін одразу переходить до «Delete pet».
- Якщо «Verify deletion» бачить, що тварина досі існує, колекція повторює `DELETE` через `pm.sendRequest`.
- Наприкінці робочі змінні (`petId`, `petBody`, `expectedPet`) очищаються.

**Змінні колекції:**

| Змінна | Призначення |
|---|---|
| `baseUrl` | `https://petstore3.swagger.io/api/v3`. Перевизначається через environment або `--env-var` |
| `petSchema` | JSON-схема Pet зі специфікації |
| `helpers` | спільні перевірки, які підключаються в тестах через `eval()`. Скрипти різних запитів у Postman не мають спільної області видимості |
| `petId`, `petBody`, `expectedPet` | стан прогону, заповнюється під час виконання |

## Запуск

### Postman
Import → `collections/petstore-collection.json` → правою кнопкою на колекції → **Run collection**.

### Newman (CLI)
Потрібен Node.js 18+.

```bash
npx newman run collections/petstore-collection.json
```

З JUnit- і HTML-звітами:

```bash
npx -p newman -p newman-reporter-htmlextra newman run collections/petstore-collection.json \
  -r cli,junit,htmlextra \
  --reporter-junit-export results/junit.xml \
  --reporter-htmlextra-export reports/index.html
```

Інший стенд:

```bash
npx newman run collections/petstore-collection.json --env-var baseUrl=https://my-env/api/v3
```

## CI: GitHub Actions

Workflow `.github/workflows/newman.yml` — **API regression (Newman)**.

**Коли запускається:**

| Тригер | Перевірка Jira | Регресія |
|---|---|---|
| push у `main` (змінилися `collections/**`, `scripts/**` або workflow) | ні | завжди |
| вручну: Actions → API regression (Newman) → **Run workflow** | ні | завжди |
| вручну з прапорцем **jira_gate** | так | лише якщо знайдено тікети |
| розклад: **щопонеділка о 05:00 UTC** (`0 5 * * 1`) | так | лише якщо знайдено тікети |

Jobs: `jira-gate` → `newman` → `publish-report`.

**Що робить:** Node 20, `newman@6` + `newman-reporter-htmlextra`, репортери `cli`, `json`, `htmlextra`.

### Jira gate

Job `jira-gate` запускає `scripts/jira-gate.sh`. Він шукає в Jira (`https://dragonelf150991testing.atlassian.net`) тікети за JQL:

```
labels = "api-testing" AND status = "Ready For QA" ORDER BY key ASC
```

Лейбл і статус записано так, як вони є в Jira: лейбл `api-testing`, статус `Ready For QA` з великою «F».

Як працює:
1. **Секрети.** Якщо немає `JIRA_EMAIL` або `JIRA_API_TOKEN`, gate падає з явною помилкою. Запуск за розкладом не пропускається мовчки.
2. **Перевірка входу.** `GET /rest/api/3/myself` має повернути 200 з активним `accountId`, а заголовок `X-Seraph-LoginReason` не повинен містити `FAILED` чи `DENIED`. Інакше gate падає. Причина: Jira вміє відповідати анонімно, тобто 200 і 0 тікетів, і без цієї перевірки зламаний токен виглядав би як «тікетів немає».
3. **Пошук.** `POST /rest/api/3/search/jql`, з пагінацією через `nextPageToken`.
4. **Результат.** Знайдені тікети з посиланнями потрапляють у **summary запуску**.
   - Якщо тікети є, регресія виконується.
   - Якщо тікетів 0, регресія пропускається, а прогін лишається зеленим з поясненням у summary.

Якщо gate упав, регресія не запускається, а workflow стає червоним.

**Секрети репозиторію** (Settings → Secrets and variables → Actions):

| Секрет | Значення |
|---|---|
| `JIRA_EMAIL` | email **Atlassian-акаунта**, під яким ви входите в Jira (не email з git) |
| `JIRA_API_TOKEN` | API-токен цього акаунта, створений через **Create API token** (класичний, без scopes) на https://id.atlassian.com/manage-profile/security/api-tokens |

Встановити з терміналу (потрібен `gh auth login`):

```powershell
gh secret set JIRA_EMAIL --repo yozh150991/ai-api-testing --body "<email Atlassian-акаунта>"
gh secret set JIRA_API_TOKEN --repo yozh150991/ai-api-testing
```

Друга команда попросить вставити токен. Так він не потрапить в історію команд.

Як перевірити: Actions → API regression (Newman) → Run workflow → ✅ **jira_gate** → Run. Знайдені тікети з'являться в summary запуску.

**Де шукати результати:**

| Що | Де |
|---|---|
| Лог Newman | лог job «Run Petstore collection», крок «Run collection» |
| JSON-звіт | артефакт `newman-report` (`newman-report.json`) |
| HTML-звіт | артефакт `newman-html-report` (`index.html`) |
| HTML-звіт онлайн | **https://yozh150991.github.io/ai-api-testing/** — останній прогін з `main` |

**Як влаштовано:**
- Артефакти й публікація на Pages виконуються навіть тоді, коли assertions падають. Червоний прогін теж отримує звіт, а сам job при цьому лишається червоним.
- Публікація — окремий job `publish-report` (`actions/deploy-pages`). Він працює тільки для `main` і має права лише `pages: write` та `id-token: write`.
- `publish-report` запускається лише тоді, коли Newman справді відпрацював і створив звіт, хай навіть із впалими assertions. Якщо регресію пропустив gate, якщо gate упав або Newman не встиг стартувати, публікації немає, і на Pages лишається попередній звіт.
- Pages у налаштуваннях репозиторію: **Settings → Pages → Source: GitHub Actions**.

## Структура

```
.github/workflows/newman.yml   CI: Jira gate, прогін Newman, артефакти, публікація на Pages
scripts/jira-gate.sh           перевірка Jira: вхід (/myself) + пошук тікетів (/search/jql)
collections/   Postman-колекції
results/       машинні результати прогонів (JUnit XML тощо) — не комітяться
reports/       HTML-звіти — не комітяться
```

## Відомий стан публічного стенду

Станом на 2026-12-02 публічний сендбокс відповідає `500` на `POST /pet` навіть для валідного тіла. Тому «Create pet» зараз червоний, і прогін переходить одразу до прибирання. Це дефект стенду, а не колекції: на сервері, що працює за специфікацією, колекція проходить усі 22 перевірки.

Поточні падіння і відповідні баги в Jira: `POST /pet` → 500 (SCRUM-19), `DELETE /pet/{id}` для неіснуючого id → 500 (SCRUM-31), `GET /pet/{id}` для неіснуючого id → 500 замість 404 (SCRUM-21).
