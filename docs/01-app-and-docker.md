# שלב 1 – האפליקציה ו-Docker

> המסמך הזה בשבילך: להבין כל קובץ, ולדעת לענות כשישאלו עליו בראיון.

## מה בנינו בשלב הזה?

**TaskFlow** – רשימת משימות פשוטה. האפליקציה עצמה **בכוונה פשוטה**:
הפרויקט הוא פרויקט DevOps, אז מה שמעניין הוא *איך היא רצה*, לא *מה היא עושה*.
אם שואלים אותך בראיון "למה אפליקציה כל כך פשוטה?" – זו התשובה:
> "בחרתי אפליקציה פשוטה כדי שהפוקוס יהיה על התשתית: Kubernetes, Helm, ניטור, סקיילינג, גיבויים וסודות."

### שלוש השכבות (3-tier)

```
דפדפן  ──►  Frontend (Nginx)  ──/api──►  Backend (FastAPI)  ──►  PostgreSQL
            מגיש HTML/JS                  לוגיקה + API              שומר נתונים
```

| שכבה | טכנולוגיה | תפקיד |
|---|---|---|
| Frontend | Nginx + HTML/JS | מגיש את דף האינטרנט, ומעביר בקשות `/api` ל-Backend (reverse proxy) |
| Backend | Python FastAPI | ה-API: יצירה / קריאה / עדכון / מחיקה של משימות |
| Database | PostgreSQL | שומר את המשימות |

## מסלול של בקשה אחת (חשוב לדעת להסביר!)

1. המשתמש לוחץ "Add" בדפדפן.
2. ה-JavaScript שולח `POST /api/tasks` – **לאותה כתובת** שממנה הדף הגיע.
3. Nginx רואה שהנתיב מתחיל ב-`/api/` ומעביר (proxy) את הבקשה ל-Backend.
4. FastAPI בודק שהקלט תקין (כותרת לא ריקה, עד 200 תווים), שומר ב-PostgreSQL, ומחזיר את המשימה החדשה.
5. ה-JavaScript טוען מחדש את הרשימה ומציג אותה.

**למה דרך Nginx ולא ישירות ל-Backend?** כי ככה הדפדפן מדבר רק עם כתובת אחת:
אין בעיות CORS, וה-Backend לא חייב להיות חשוף לאינטרנט.

## הקבצים – אחד אחד

### Backend – `app/backend/`

| קובץ | מה יש בו |
|---|---|
| `app/db.py` | החיבור למסד הנתונים וטבלת `tasks`. פרטי החיבור מגיעים מ-**משתני סביבה** (`DB_HOST`, `DB_USER`, `DB_PASSWORD`...) |
| `app/main.py` | ה-API עצמו + 3 נקודות קצה של DevOps (למטה) |
| `tests/` | 4 טסטים אוטומטיים. רצים על SQLite כדי שלא יצטרכו מסד נתונים אמיתי |
| `Dockerfile` | איך בונים את ה-Image |
| `requirements.txt` | הספריות שהאפליקציה צריכה |

**שלוש נקודות הקצה החשובות ל-DevOps:**

| נתיב | למה הוא קיים | מי משתמש בו |
|---|---|---|
| `/healthz` | "התהליך חי?" – תמיד מחזיר 200 | Kubernetes **livenessProbe** – אם נכשל, מאתחלים את הקונטיינר |
| `/readyz` | "אני מוכן לקבל תעבורה?" – בודק שיש חיבור למסד הנתונים | Kubernetes **readinessProbe** – אם נכשל, מפסיקים לשלוח אליו תעבורה (בלי לאתחל) |
| `/metrics` | מספר בקשות, זמני תגובה, שגיאות | **Prometheus** – אוסף את זה כל כמה שניות |

**עוד שני דברים חכמים ב-Backend:**
- **ניסיונות חוזרים בהפעלה** (`wait_for_db_and_create_tables`): ב-Kubernetes ה-Backend יכול לעלות לפני מסד הנתונים. במקום לקרוס מיד, הוא מנסה 10 פעמים עם הפסקה של 3 שניות.
- **`pool_pre_ping`**: לפני כל שימוש בחיבור למסד הנתונים בודקים שהוא עדיין חי. אם ה-DB אותחל, האפליקציה לא תיתקע עם חיבורים מתים.

### Frontend – `app/frontend/`

| קובץ | מה יש בו |
|---|---|
| `html/index.html`, `app.js`, `style.css` | הדף עצמו. ה-JS קורא ל-`/api/tasks` |
| `default.conf.template` | הגדרות Nginx: מגיש את הדף, מעביר `/api` ל-Backend, `/healthz` לבדיקות, ופורט 8081 למטריקות |
| `Dockerfile` | בונה Image על בסיס Nginx |

**למה "template"?** בתוך הקובץ כתוב `${BACKEND_URL}`. כשהקונטיינר עולה, Nginx מחליף את זה בערך של משתנה הסביבה.
ככה **אותו Image** עובד גם ב-docker-compose (`http://backend:8000`) וגם ב-Kubernetes (שם ה-Service).

### `docker-compose.yml`

מריץ את שלושת השירותים ביחד על המחשב שלך, לפיתוח בלבד. דברים ששווה לשים לב אליהם:
- **`healthcheck` + `condition: service_healthy`** – ה-Backend מחכה עד ש-Postgres באמת מוכן, לא רק עד שהקונטיינר עלה.
- **`volumes: pgdata`** – הנתונים נשמרים גם אחרי `docker compose down`.
- **שמות שירותים כ-hostname** – ה-Backend מתחבר ל-`db`, ו-Docker מתרגם את השם הזה לכתובת של הקונטיינר.

## Best practices ב-Dockerfiles (שאלה קלאסית בראיונות!)

| מה עשינו | למה |
|---|---|
| `python:3.12-slim` / `nginx-unprivileged:alpine` | Images קטנים = הורדה מהירה ופחות חולשות אבטחה |
| `COPY requirements.txt` **לפני** `COPY app` | **Layer caching**: אם רק הקוד השתנה, Docker לא מתקין את הספריות מחדש. ה-build לוקח שניות במקום דקות |
| `pip install --no-cache-dir` | לא שומרים את קבצי ההורדה של pip בתוך ה-Image |
| `USER 10001` / nginx-unprivileged | **לא רצים כ-root**. אם מישהו פורץ לקונטיינר, יש לו פחות הרשאות |
| `PYTHONUNBUFFERED=1` | הלוגים יוצאים מיד, וזה חשוב כדי לראות אותם ב-`kubectl logs` |
| `.dockerignore` | לא מעתיקים ל-Image דברים מיותרים (venv, טסטים) |
| קונפיגורציה ממשתני סביבה | **Build once, run anywhere**: אותו Image ל-dev, staging ו-prod (עיקרון מ-12-Factor App) |

## איך מריצים

```powershell
# טסטים של ה-Backend (בלי Docker)
cd app\backend
python -m venv .venv
.\.venv\Scripts\python -m pip install -r requirements-dev.txt
.\.venv\Scripts\python -m pytest -q
```

```powershell
# כל האפליקציה (צריך Docker Desktop)
docker compose up --build
# פותחים http://localhost:8080
# ה-API ישירות: http://localhost:8000/docs  |  מטריקות: http://localhost:8000/metrics
```

---

## שאלות ראיון – שלב 1

<details><summary><b>1. ספר לי על הפרויקט שלך.</b></summary>

"בניתי סביבת Production על EKS לאפליקציה בשלוש שכבות: Frontend ב-Nginx, Backend ב-Python FastAPI ו-PostgreSQL.
כל שירות נארז ב-Docker ונפרס עם Helm Chart משלו, והכל מנוהל מקובץ Helmfile אחד.
יש ניטור עם Prometheus ו-Grafana, סקיילינג אוטומטי של פודים ושל שרתים, גיבויים אוטומטיים ל-S3, וסודות שמגיעים מ-AWS Secrets Manager ולא נמצאים ב-Git."
(את התשובה הזו תעדכן ככל שנתקדם.)
</details>

<details><summary><b>2. מה ההבדל בין Image ל-Container?</b></summary>

Image הוא תבנית קבועה שאי אפשר לשנות (קבצים + הגדרות). Container הוא מופע רץ של Image.
אנלוגיה: Image הוא כמו class, ו-Container הוא כמו object. מאותו Image אפשר להריץ הרבה Containers.
</details>

<details><summary><b>3. למה העתקת את requirements.txt לפני הקוד ב-Dockerfile?</b></summary>

בגלל layer caching. כל שורה ב-Dockerfile יוצרת layer, ו-Docker משתמש ב-cache כל עוד שום דבר לפניה לא השתנה.
הספריות משתנות לעיתים רחוקות והקוד משתנה כל הזמן. לכן מתקינים ספריות קודם, ואז build אחרי שינוי קוד לוקח שניות.
</details>

<details><summary><b>4. למה הקונטיינר לא רץ כ-root?</b></summary>

עיקרון ה-least privilege. אם יש חולשה באפליקציה ותוקף משתלט על התהליך, הוא מקבל משתמש רגיל ולא root.
זה מקטין את הנזק האפשרי, ובחלק מה-clusters יש מדיניות (Pod Security Standards) שבכלל לא מרשה להריץ כ-root.
</details>

<details><summary><b>5. מה ההבדל בין liveness probe ל-readiness probe?</b></summary>

- **Liveness** ("אתה חי?"): אם נכשל, Kubernetes **מאתחל** את הקונטיינר. אצלי: `/healthz`.
- **Readiness** ("אתה מוכן?"): אם נכשל, Kubernetes **מוציא את הפוד מה-Service** ולא שולח אליו תעבורה, אבל לא מאתחל. אצלי: `/readyz`, שבודק את מסד הנתונים.

**למה לא לבדוק את ה-DB ב-liveness?** כי אם ה-DB נופל, כל הפודים של ה-Backend יאותחלו בלולאה. זה לא יעזור, רק יוסיף עומס.
</details>

<details><summary><b>6. מה זה reverse proxy ולמה השתמשת בו?</b></summary>

שרת שמקבל בקשות מהלקוח ומעביר אותן לשרת אחר מאחוריו. אצלי Nginx מעביר את `/api/*` ל-Backend.
היתרונות: לדפדפן יש כתובת אחת (אין CORS), ה-Backend לא צריך להיות חשוף ישירות, ויש מקום אחד לשים בו כותרות, timeouts וכו'.
</details>

<details><summary><b>7. איך האפליקציה יודעת לאיזה מסד נתונים להתחבר?</b></summary>

ממשתני סביבה: `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`.
ב-docker-compose הם כתובים בקובץ. ב-Kubernetes הערכים הרגילים מגיעים מ-ConfigMap, והסיסמה מגיעה מ-Secret שנוצר אוטומטית מ-AWS Secrets Manager.
ככה הקוד וה-Image זהים בכל סביבה, ורק ההגדרות משתנות (12-Factor App).
</details>

<details><summary><b>8. מה ההבדל בין docker-compose ל-Kubernetes? למה צריך את שניהם?</b></summary>

docker-compose מריץ כמה קונטיינרים **על מחשב אחד**. הוא מעולה לפיתוח מקומי.
Kubernetes מנהל קונטיינרים **על הרבה שרתים**: מתאושש מנפילות, עושה סקיילינג, rolling updates ו-load balancing.
אני משתמש ב-compose כדי לפתח ולבדוק מהר, וב-Kubernetes ל-Production.
</details>

<details><summary><b>9. מה קורה אם ה-Backend עולה לפני מסד הנתונים?</b></summary>

ב-compose יש `depends_on` עם `service_healthy`, אז ה-Backend מחכה עד ש-Postgres עונה ל-`pg_isready`.
ב-Kubernetes אין סדר עלייה מובטח, ולכן בקוד יש לולאה שמנסה להתחבר 10 פעמים.
גם אם זה לא מצליח, הקונטיינר קורס ו-Kubernetes מאתחל אותו עד שה-DB עולה. בינתיים ה-readiness probe מונע שליחת תעבורה אליו.
</details>

<details><summary><b>10. איך בדקת שהאפליקציה עובדת?</b></summary>

יש 4 טסטים אוטומטיים עם pytest. הם בודקים את נקודות הבריאות, מחזור חיים מלא של משימה (יצירה, עדכון, מחיקה), בדיקות קלט ו-404, ושהמטריקות נחשפות.
הטסטים רצים על SQLite, כך שאפשר להריץ אותם בכל מקום, גם ב-CI, בלי מסד נתונים.
</details>

<details><summary><b>11. איך Prometheus יודע כמה בקשות היו ל-Backend?</b></summary>

הספרייה `prometheus-fastapi-instrumentator` סופרת כל בקשה ומודדת את זמן התגובה, ומציגה את הנתונים בנתיב `/metrics` בפורמט טקסט של Prometheus.
Prometheus עושה **pull**: הוא ניגש לנתיב הזה כל כמה שניות ושומר את הערכים לאורך זמן.
ב-Nginx זה עובד אחרת: הוא חושף מצב בסיסי (`stub_status`) בפורט 8081, ו-exporter שרץ לידו מתרגם את זה לפורמט של Prometheus.
</details>

<details><summary><b>12. ספר על בעיה שנתקלת בה ואיך פתרת אותה.</b></summary>

(סיפור אמיתי מהפרויקט, ומראיינים אוהבים שאלות כאלה.)
בדקתי את נקודת המטריקות של Nginx בתוך הקונטיינר עם `wget http://localhost:8081/nginx_status` וקיבלתי **Connection refused**, למרות ש-Nginx רץ ופורט 8080 עבד.
**איך חקרתי:** בדקתי בקובץ ההגדרות שבתוך הקונטיינר (`grep listen`) ש-Nginx אכן מאזין על 8081. אחר כך ניסיתי `127.0.0.1` במקום `localhost`, וזה עבד.
**הסיבה:** ב-Alpine Linux השם `localhost` מתורגם קודם ל-`::1` (IPv6), אבל Nginx האזין רק ב-IPv4.
**הפתרון:** להשתמש ב-`127.0.0.1` בכתובת שה-exporter קורא ממנה. לא הוספתי האזנה ב-IPv6, כי בסביבות שבהן IPv6 כבוי Nginx פשוט לא היה עולה.
**הלקח:** כש-"localhost לא עובד", כדאי לבדוק IPv4 מול IPv6.
</details>

<details><summary><b>13. מה ההבדל בין CMD ל-ENTRYPOINT?</b></summary>

`ENTRYPOINT` הוא הפקודה הקבועה. `CMD` הוא ברירת מחדל שאפשר לדרוס כשמריצים את הקונטיינר (`docker run image <פקודה אחרת>`).
אצלי יש רק `CMD`, כי ככה קל להריץ זמנית פקודה אחרת לצורך debug.
</details>
