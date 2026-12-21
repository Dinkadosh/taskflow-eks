# שלב 4 – CI/CD עם GitHub Actions

## ההסבר הכי פשוט

עד עכשיו, כל בדיקה הייתה ידנית: מריצים טסטים, בונים Images, מתקינים, בודקים בדפדפן. אם שוכחים שלב, משהו שבור מגיע ל-Production.

**CI/CD = רובוט שעושה את כל הבדיקות האלה לבד, בכל פעם שמישהו מעלה קוד.**

| מונח | מה זה | אנלוגיה |
|---|---|---|
| **CI** (Continuous Integration) | בכל push: טסטים, lint, בנייה, סריקה | בקרת איכות בפס ייצור. כל מוצר נבדק לפני שהוא יוצא מהמפעל |
| **CD** (Continuous Delivery) | מה שעבר את כל הבדיקות נארז ומתפרסם אוטומטית | המוצר שעבר בקרת איכות נארז ונשלח למחסן |
| **Pipeline** | רצף השלבים | הפס עצמו |
| **Job** | שלב אחד ב-Pipeline (רץ על שרת נקי משלו) | עמדה אחת בפס |
| **Runner** | השרת שמריץ את ה-Job (GitHub נותן בחינם) | העובד בעמדה |
| **Artifact** | קובץ שעובר בין Jobs (אצלנו: ה-Images) | המוצר שעובר מעמדה לעמדה |

## למה GitHub Actions ולא Jenkins?

בקורס למדנו **Jenkins**. העקרונות זהים: stages, triggers, artifacts ו-credentials. בחרתי GitHub Actions כי:
- הוא **מובנה ב-GitHub**: אין שרת להקים ולתחזק (ל-Jenkins צריך שרת שרץ 24/7).
- **חינמי** ל-repository ציבורי.
- **גלוי**: מי שנכנס ל-repository רואה ✅ ליד כל commit ואת כל היסטוריית ההרצות.

| Jenkins (מהקורס) | GitHub Actions (בפרויקט) |
|---|---|
| `Jenkinsfile` | `.github/workflows/ci.yml` |
| `stage('Test')` | `jobs: test:` |
| Agent / Node | Runner (`runs-on: ubuntu-latest`) |
| `archiveArtifacts` / `stash` | `upload-artifact` / `download-artifact` |
| Credentials | `secrets.GITHUB_TOKEN` |
| Poll SCM / Webhook | `on: push` / `on: pull_request` |

## ה-Pipeline שלנו

הקובץ: [.github/workflows/ci.yml](../.github/workflows/ci.yml)

```
  test ─────┐
  (pytest)  │
            ├──►  build + scan  ──►  e2e  ──────────────►  publish
  lint ─────┘     (2 Images,         (Kubernetes אמיתי     (רק ב-main:
  (helm lint)      Trivy)             זמני ב-kind)           ghcr.io)
```

| Job | מה הוא בודק | אם הוא נכשל |
|---|---|---|
| **test** | 4 הטסטים של ה-Backend (pytest) | הקוד שבור. לא בונים בכלל |
| **lint** | `helm lint` + `helm template` לשלושת ה-Charts | ה-Charts לא תקינים. לא בונים |
| **build** | בונה את 2 ה-Images וסורק אותם עם **Trivy** | חולשת אבטחה קריטית שיש לה תיקון. לא מתקינים |
| **e2e** | מרים cluster זמני, מתקין את ה-Charts ובודק שהכל עובד | האפליקציה לא עובדת ב-Kubernetes. לא מפרסמים |
| **publish** | מעלה את ה-Images ל-GitHub Container Registry | – |

`test` ו-`lint` רצים **במקביל** (חוסך זמן). כל השאר מחכה לקודם (`needs:`).

### 1. Build once, deploy the same artifact
העיקרון הכי חשוב ב-Pipeline: **ה-Images נבנים פעם אחת בלבד.**
- ה-Job `build` בונה ושומר כל Image כקובץ (`.tar`), ומעלה אותו כ-artifact.
- ה-Job `e2e` מוריד **את אותו קובץ בדיוק** ובודק אותו.
- ה-Job `publish` מוריד **את אותו קובץ בדיוק** ומעלה אותו ל-registry.

**למה?** אם בונים מחדש בכל שלב, ה-Image שמתפרסם הוא לא בדיוק זה שנבדק (למשל, base image התעדכן באמצע). ככה אפשר להיות בטוחים ב-100% שמה שעבר בדיקה זה מה שעולה.

### 2. סריקת אבטחה (Trivy)
Trivy בודק כל חבילה בתוך ה-Image מול מאגר של חולשות ידועות (CVE).
- **נכשל רק על CRITICAL** (הכי חמור), ורק אם **יש תיקון** (`ignore-unfixed`). אין טעם לחסום על בעיה שאי אפשר לתקן.
- **זה תפס בעיה אמיתית!** ראו "בעיות שנתקלנו בהן" למטה.

### 3. בדיקת E2E בתוך Kubernetes אמיתי (kind)
**kind** = "Kubernetes IN Docker". כל שרת הוא קונטיינר, אז cluster שלם עולה תוך דקה על ה-Runner ונמחק בסוף.
- **3 שרתים כמו ב-Production:** control-plane, שרת אפליקציה (`role=app`), ושרת DB (`role=db` + taint).
- מתקינים את ה-Charts **האמיתיים** שלנו עם `helm install`.
- **בדיקה 1:** פוד ה-DB נמצא על שרת ה-DB, ורק עליו (`test "$node" = "taskflow-ci-worker2"`).
- **בדיקה 2:** יוצרים משימה דרך ה-Frontend (`POST /api/tasks`), ובודקים שהיא חוזרת ב-`GET`. זה מוכיח שכל השרשרת עובדת: **Nginx → API → Postgres**.
- אם משהו נכשל, step של `Debug info` מדפיס פודים, events ולוגים, כדי שיהיה קל להבין למה.

**למה kind ולא minikube?** מקומית אנחנו משתמשים ב-minikube, כמו בקורס. ב-CI, ‏kind הוא הסטנדרט: עולה מהר יותר ויש לו Action רשמי.

### 4. פרסום ל-GitHub Container Registry (GHCR)
- **רק ב-push ל-main**, לא ב-Pull Requests. קוד שעוד לא אושר לא מתפרסם.
- **תגית = 7 התווים הראשונים של ה-commit** (למשל `f32b993`), ובנוסף `latest`.
  - **למה לא רק `latest`?** כי `latest` משתנה כל הזמן. עם תגית של commit יודעים **בדיוק** איזה קוד רץ, ואפשר לחזור לגרסה קודמת (rollback).
- ההתחברות ל-registry היא עם `GITHUB_TOKEN`: טוקן **זמני** ש-GitHub יוצר אוטומטית לכל הרצה. אין סיסמה ששמורה בשום מקום.

**התוצאה:** ‏`ghcr.io/dinkadosh/taskflow-backend` ו-`ghcr.io/dinkadosh/taskflow-frontend`, ציבוריים.

### 5. אבטחה ב-Pipeline עצמו
- **`permissions: contents: read`** כברירת מחדל: הכי מעט הרשאות שאפשר (least privilege). רק ה-Job `publish` מקבל `packages: write`.
- **סיסמאות ה-DB ב-e2e** נוצרות אקראית (`openssl rand`) בכל הרצה ונעלמות בסופה.
- **`concurrency`**: אם מעלים שני commits ברצף, ההרצה הישנה מתבטלת. חוסך זמן ומשאבים.

## בעיות שנתקלנו בהן (סיפורים לראיון)

### 1. "עובד אצלי, לא עובד ב-CI"
**סימפטום:** הטסטים עברו מקומית, אבל ב-CI נכשלו עם `ModuleNotFoundError: No module named 'app'`.
**חקירה:** מקומית הרצתי `python -m pytest`, וב-CI הרצתי `pytest`. ההבדל: `python -m` מוסיף את התיקייה הנוכחית לנתיב החיפוש של Python, ו-`pytest` לבד לא.
**פתרון:** קובץ [pytest.ini](../app/backend/pytest.ini) עם `pythonpath = .`. עכשיו זה עובד בשתי הדרכים.
**לקח:** סביבת CI היא "מחשב נקי". זה בדיוק התפקיד שלה: לתפוס הבדלים בין המחשב שלי לבין כל מקום אחר.

### 2. Trivy חסם Image עם חולשות קריטיות
**סימפטום:** ה-Job `build` נכשל על ה-Frontend: **3 חולשות CRITICAL** (ב-OpenSSL וב-brotli).
**חקירה:**
1. ה-base image היה `nginx-unprivileged:1.27-alpine`, ישן.
2. שדרגתי ל-1.30 ועדיין נמצאו **5** חולשות קריטיות: 4 ב-nginx עצמו, ואחת ב-brotli.
3. הוספתי `apk upgrade` בזמן הבנייה (מתקין את תיקוני האבטחה של מערכת ההפעלה). brotli תוקן, אבל nginx לא, כי ה-image הרשמי נועל את הגרסה שלו.
4. ב-1.31 (ענף ה-mainline, ש-nginx עצמם ממליצים עליו) כל החולשות תוקנו.

**פתרון:** `nginx-unprivileged:1.31-alpine` + `apk upgrade`. בדקתי מקומית עם Trivy **לפני** שהעליתי שוב, ווידאתי שהקונטיינר עדיין עובד ורץ כ-non-root.
**לקח:** בלי הסריקה, היינו מעלים ל-Production Image עם חולשות ידועות ולא היינו יודעים. זו בדיוק הסיבה לשים סריקה ב-Pipeline: **shift-left security**, למצוא בעיות אבטחה מוקדם, לפני שהן מגיעות ל-Production.

## איך רואים את זה

- **ב-GitHub:** הלשונית **Actions** ב-repository. כל הרצה, כל Job, וכל שורת לוג.
- **הבאדג' ב-README:** ✅ ירוק = ה-Pipeline האחרון עבר.
- **ה-Images:** בעמוד ה-repository, תחת **Packages**.
- **להריץ ידנית:** ‏Actions → CI → **Run workflow** (בזכות `workflow_dispatch`).

## שאלות ראיון – שלב 4

<details><summary><b>1. מה ההבדל בין CI, Continuous Delivery ו-Continuous Deployment?</b></summary>

- **CI:** כל שינוי קוד נבדק אוטומטית (טסטים, lint, build).
- **Continuous Delivery:** מה שעבר את הבדיקות **מוכן** ל-Production (נארז ומתפרסם), אבל ה-deploy עצמו ידני (לחיצת כפתור).
- **Continuous Deployment:** גם ה-deploy ל-Production אוטומטי, בלי אדם באמצע.

אצלי זה **Continuous Delivery**: ה-Images מתפרסמים אוטומטית, וה-deploy ל-EKS יהיה עם `helmfile apply`.
</details>

<details><summary><b>2. תאר את ה-Pipeline שלך.</b></summary>

חמישה Jobs: `test` (pytest) ו-`lint` (helm lint) במקביל. אחריהם `build`, שבונה את שני ה-Images וסורק אותם עם Trivy. אחר כך `e2e`, שמרים cluster זמני ב-kind עם הפרדה בין שרתי אפליקציה לשרת DB, מתקין את ה-Charts ובודק שאפשר ליצור משימה דרך Nginx, ה-API ו-Postgres. בסוף, רק ב-main, ‏`publish` מעלה את ה-Images ל-GHCR עם תגית של ה-commit.
</details>

<details><summary><b>3. מה זה "build once, deploy the same artifact" ולמה זה חשוב?</b></summary>

בונים את ה-Image פעם אחת ומעבירים **את אותו קובץ** לבדיקה ולפרסום. אם בונים מחדש בכל שלב, ה-Image שמתפרסם יכול להיות שונה מזה שנבדק (base image התעדכן, תלות השתנתה). אצלי `build` שומר את ה-Image כ-artifact, ו-`e2e` ו-`publish` מורידים את אותו קובץ.
</details>

<details><summary><b>4. למה לתייג Images עם ה-commit SHA ולא רק latest?</b></summary>

`latest` משתנה בכל build, אז אי אפשר לדעת איזה קוד רץ, ואי אפשר לחזור אחורה. עם SHA (`f32b993`) כל Image קשור ל-commit מסוים: רואים בדיוק מה השתנה, ו-rollback זה פשוט להחזיר את התגית הקודמת. בנוסף, Kubernetes עם `latest` ו-`IfNotPresent` עלול בכלל לא למשוך את הגרסה החדשה.
</details>

<details><summary><b>5. איך ה-Pipeline מתחבר ל-registry בלי לשמור סיסמה?</b></summary>

עם `GITHUB_TOKEN`: טוקן ש-GitHub יוצר אוטומטית לכל הרצה, ופג בסופה. נתתי לו רק את ההרשאה שצריך (`packages: write`), ורק ב-Job `publish`. שאר ה-Jobs רצים עם `contents: read` בלבד. ב-AWS העיקרון יהיה זהה: **OIDC** במקום מפתחות קבועים, כלומר ה-Pipeline מקבל הרשאה זמנית מ-AWS.
</details>

<details><summary><b>6. ספר על בעיה שפתרת ב-CI.</b></summary>

שתיים:
1. **"עובד אצלי":** הטסטים עברו מקומית אבל נכשלו ב-CI עם `No module named 'app'`. גיליתי שמקומית הרצתי `python -m pytest`, שמוסיף את התיקייה לנתיב, וב-CI `pytest`. פתרתי עם `pytest.ini`.
2. **Trivy:** הסריקה חסמה את ה-Frontend עם חולשות CRITICAL. שדרוג ל-1.30 לא הספיק, ו-`apk upgrade` תיקן רק את ספריות מערכת ההפעלה. שדרגתי ל-nginx 1.31, ובדקתי מקומית עם Trivy לפני שהעליתי שוב.

הלקח: הסריקה מנעה שחרור של Image פגיע ל-Production.
</details>

<details><summary><b>7. מה בודק ה-Job של e2e ולמה זה עדיף על טסטים בלבד?</b></summary>

טסטים בודקים את הקוד. e2e בודק את **כל המערכת**: שה-Image עולה, שה-Charts תקינים, שה-taint וה-affinity שולחים את ה-DB לשרת הנכון, שה-Secret מחובר, ושה-Frontend מגיע ל-Backend ול-DB. הרבה תקלות (שם Service שגוי, port, הרשאות) לא נתפסות בטסטים של קוד בכלל.
</details>

<details><summary><b>8. למה kind ב-CI ולא minikube?</b></summary>

kind מריץ כל שרת כקונטיינר Docker, אז cluster שלם עולה תוך דקה על Runner, בלי VM. יש לו Action רשמי (`helm/kind-action`). מקומית אני משתמש ב-minikube (נוח יותר ל-addons ולפיתוח). ה-Charts זהים בשניהם.
</details>

<details><summary><b>9. Trivy נכשל על חולשה שאין לה תיקון. מה עושים?</b></summary>

לכן הגדרתי `ignore-unfixed: true`: אין טעם לחסום על משהו שאי אפשר לתקן. אם חולשה מסוימת לא רלוונטית (למשל רכיב שלא בשימוש), אפשר להוסיף אותה לקובץ `.trivyignore` **עם הסבר ותאריך תפוגה**, כדי שיחזרו לבדוק אותה. לא מכבים את הסריקה.
</details>

<details><summary><b>10. למה `publish` רץ רק ב-main?</b></summary>

Pull Request זה קוד שעוד לא עבר code review. הוא עובר את כל הבדיקות (test, lint, build, e2e), כדי שהמבקר יראה שהוא תקין, אבל לא מתפרסם. רק אחרי merge ל-main יש Image רשמי. זה גם מונע ממישהו לפרסם Image דרך PR.
</details>

<details><summary><b>11. Pipeline לוקח הרבה זמן. איך מקצרים?</b></summary>

- **מקביליות:** `test` ו-`lint` רצים יחד, וגם שני ה-Images נבנים במקביל (matrix).
- **Cache:** ‏pip cache, ו-Docker layer cache (`cache-from: type=gha`). שכבות שלא השתנו לא נבנות מחדש.
- **`concurrency`:** הרצה ישנה מתבטלת כשמגיע commit חדש.
- **Fail fast:** אם הטסטים נכשלים, לא מבזבזים זמן על בנייה.
</details>

<details><summary><b>12. מה עשית עם Jenkins בקורס, ואיך זה קשור?</b></summary>

בקורס בניתי Pipelines ב-Jenkins. העקרונות זהים: stages, artifacts, credentials ו-triggers. בפרויקט בחרתי GitHub Actions כי הקוד כבר ב-GitHub, אין שרת לתחזק, והוא חינמי ל-repository ציבורי. ב-Jenkins הייתי כותב את אותם stages ב-`Jenkinsfile`, עם agent שיש עליו Docker.
</details>

<details><summary><b>13. מה השלב הבא ב-Pipeline?</b></summary>

**CD ל-EKS:** אחרי `publish`, ‏Job שמתחבר ל-AWS עם OIDC (בלי מפתחות קבועים), ומריץ `helmfile -e production apply` עם תגית ה-Image החדשה. אפשר גם להוסיף אישור ידני לפני Production (`environment` עם required reviewers ב-GitHub).
</details>
