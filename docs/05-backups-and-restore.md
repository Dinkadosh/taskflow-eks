# שלב 5 – גיבוי ושחזור של מסד הנתונים

## ההסבר הכי פשוט

ה-DB הוא הדבר היחיד בפרויקט שאי אפשר לבנות מחדש. את הקוד יש ב-Git ואת ה-Images יש ב-registry, אבל אם המשימות של המשתמשים נמחקות, הן אבודות.

**גיבוי** = פעם ביום מעתיקים את כל ה-DB לקובץ, ושומרים אותו **מחוץ לשרת** (ב-S3).
**שחזור** = מורידים את הקובץ ומחזירים את ה-DB למצב שהיה בו.

> **הכלל החשוב ביותר: גיבוי שלא בדקת שאפשר לשחזר ממנו הוא לא גיבוי.** לכן בנינו גם תרגיל שחזור אוטומטי שרץ בכל push ב-CI.

| מונח | מה זה | אנלוגיה |
|---|---|---|
| **CronJob** | Job שרץ לפי לוח זמנים (`0 2 * * *` = כל יום ב-02:00) | שעון מעורר |
| **pg_dump** | הכלי של Postgres ששומר את כל ה-DB לקובץ | צילום של כל המסמכים בארכיון |
| **pg_restore** | מחזיר את ה-DB מהקובץ | החזרת המסמכים מהצילום |
| **S3** | אחסון קבצים בענן של AWS (bucket = "תיקייה") | כספת מחוץ לבניין |
| **SeaweedFS** | אחסון מקומי וחינמי **שמדבר בדיוק כמו S3** | כספת תרגול, עם אותו מנעול ואותו מפתח |

## למה SeaweedFS ולא AWS S3?

החלטנו להישאר בחינם. **SeaweedFS** (קוד פתוח, רישיון Apache-2.0) מדבר ב-API של S3, ולכן:
- **הקוד של הגיבוי זהה לגמרי.** משתמשים באותו `aws s3 cp` הרשמי של AWS.
- **ההבדל היחיד** הוא משתנה סביבה אחד: `AWS_ENDPOINT_URL=http://s3-local.storage:8333`. ב-AWS לא מגדירים אותו, וה-CLI הולך ל-S3 האמיתי.

> **למה לא MinIO?** זו החלופה המוכרת, אבל היא כבר לא מפיצה Images חינמיים (ה-repository שלה ב-Docker Hub נמחק). בדקתי ובחרתי חלופה פעילה. זו גם תשובה טובה בראיון: "בדקתי שהכלי עדיין מתוחזק לפני שבחרתי בו".

## מה בנינו

```
       ┌──────────── שרת DB (role=db) ────────────┐
       │                                           │
       │  Postgres  ◄── pg_dump ──  backup Job     │
       │                              │            │
       └──────────────────────────────┼────────────┘
                                      │ aws s3 cp
                                      ▼
              S3 bucket "taskflow-backups/postgres/"
              (local: SeaweedFS · AWS: real S3 + lifecycle)
```

### 1. CronJob של גיבוי ([backup-cronjob.yaml](../charts/database/templates/backup-cronjob.yaml))
פוד אחד עם **שני קונטיינרים** שחולקים תיקייה זמנית (`emptyDir`):
1. **`dump`** (init container, image של `postgres:18-alpine`): מריץ `pg_dump`, ואז בודק שהקובץ תקין עם `pg_restore --list`.
2. **`upload`** (image של `amazon/aws-cli`): מעלה את הקובץ ל-S3 ומוודא שהוא הגיע.

**למה שני קונטיינרים?** ככה משתמשים בשני Images **רשמיים**, כל אחד עם כלי אחד, במקום לבנות ולתחזק Image משלנו שיש בו את שניהם. ה-init container רץ **לפני** הקונטיינר הראשי, אז הסדר מובטח.

**שם הקובץ כולל תאריך ושעה**, למשל `tasks-20261221-231058.dump`. ככה כל גיבוי נשמר בנפרד, וקל למצוא את האחרון.

**הגדרות חשובות:**
| הגדרה | למה |
|---|---|
| `concurrencyPolicy: Forbid` | אף פעם לא שני גיבויים בו-זמנית |
| `backoffLimit: 2` | אם נכשל, מנסה שוב פעמיים, ואז מסומן Failed (ומגיעה התראה) |
| `activeDeadlineSeconds: 900` | גיבוי שנתקע נעצר אחרי 15 דקות |
| `successfulJobsHistoryLimit: 3` | שומר רק 3 Jobs ישנים, כדי לא למלא את ה-cluster |
| `--format=custom` | פורמט דחוס של Postgres, שמאפשר שחזור גמיש עם `pg_restore` |
| `postgres:18-alpine` | **אותה גרסה ראשית כמו השרת (18)**. ‏pg_dump ישן יותר לא יעבוד מול שרת חדש יותר |

### 2. שחזור ([restore-cronjob.yaml](../charts/database/templates/restore-cronjob.yaml))
**טריק נחמד:** השחזור מוגדר גם הוא כ-CronJob, אבל **מושבת** (`suspend: true`), כך שהוא אף פעם לא רץ לבד. הוא קיים רק כ"תבנית מוכנה", ושחזור הוא פקודה אחת:
```bash
kubectl create job restore-now --from=cronjob/database-restore -n production
```
1. **`download`** (aws-cli): מוריד את הגיבוי **האחרון** (או קובץ מסוים, אם הגדרנו `backup.restoreFile`).
2. **`restore`** (postgres): ‏`pg_restore --clean --single-transaction`:
   - `--clean`: מוחק את הטבלאות הקיימות לפני השחזור.
   - `--single-transaction`: **הכל או כלום.** אם משהו נכשל באמצע, שום דבר לא משתנה, ולא נשאר DB חצי משוחזר.
   - `backoffLimit: 0`: שחזור שנכשל **לא** מנסים שוב אוטומטית. בן אדם צריך לבדוק מה קרה.

גם גיבוי ידני, למשל לפני שדרוג, הוא פקודה אחת:
```bash
kubectl create job backup-now --from=cronjob/database-backup -n production
```

### 3. הרשאות: איך הגיבוי מתחבר ל-S3?
| | מקומית (minikube / CI) | ב-AWS (EKS) |
|---|---|---|
| **איפה S3** | `AWS_ENDPOINT_URL` = שירות SeaweedFS | לא מוגדר, ולכן S3 האמיתי |
| **איך מתחברים** | מפתחות מ-Secret (`backup-s3-credentials`) | **IRSA**, בלי מפתחות בכלל |

**IRSA** (IAM Roles for Service Accounts): ל-ServiceAccount של הגיבוי יש annotation שמקשר אותו ל-**IAM Role** ב-AWS. ‏AWS נותן לפוד הרשאה **זמנית**, ו**רק** ל-bucket של הגיבויים. אין מפתח קבוע שיכול לדלוף. הכל כבר מוכן ב-[values/production/database.yaml](../values/production/database.yaml).

### 4. אבטחה בפודים
- רצים כ-**non-root** (משתמש 70), עם `drop: ["ALL"]` capabilities ו-`allowPrivilegeEscalation: false`.
- הסיסמה של ה-DB נלקחת **מאותו Secret** שה-DB משתמש בו, ולא כתובה בשום מקום.
- הגיבוי רץ על **שרת ה-DB** (אותה toleration ו-affinity כמו Postgres), ליד שכבת הנתונים.

### 5. ניטור: התראה כשהגיבוי לא עובד
גיבוי שנכשל בשקט הוא הגרוע מכל: מגלים אותו רק ביום שצריך אותו. לכן הוספנו שתי התראות ל-Prometheus:
| התראה | מתי |
|---|---|
| **DatabaseBackupFailed** | Job של גיבוי נכשל |
| **DatabaseBackupTooOld** (critical) | אין גיבוי מוצלח ב-**26 השעות** האחרונות (יומי + שעתיים מרווח) |

המידע מגיע מ-**kube-state-metrics** (חלק מ-kube-prometheus-stack), שמדווח מתי היה הגיבוי המוצלח האחרון.

### 6. Lifecycle (ב-AWS)
המסמך של הקורס דורש: **IA אחרי 30 יום, Glacier אחרי 60, מחיקה אחרי 90**. אלה כללים של ה-bucket ב-S3, שמעבירים קבצים ישנים לאחסון זול יותר ומוחקים אותם בסוף. הם יוגדרו ב-Terraform יחד עם ה-bucket. מקומית אין בזה צורך.

## תרגיל השחזור: ההוכחה שזה עובד

[tests/backup-restore-test.sh](../tests/backup-restore-test.sh) מריץ תרחיש אסון מלא:

```
1. כותב שורת "סימון" ל-DB        →  rows before backup: 5
2. מגבה ל-S3                      →  Backup OK: s3://taskflow-backups/postgres/tasks-....dump
3. אסון: DELETE FROM tasks        →  rows now: 0
4. משחזר את הגיבוי האחרון         →  Downloaded ... / Restore OK
5. בודק                           →  rows after restore: 5 (before: 5), marker found: 1
                                     PASS: backup and restore work
```

**הוא רץ בשני מקומות:** על ה-minikube שלך, ו**בכל push ב-CI** (ב-kind). כלומר, כל שינוי בפרויקט בודק אוטומטית שאפשר עדיין לשחזר.

**בדקתי גם ידנית** שאחרי השחזור האפליקציה ממשיכה לעבוד, וכשיצרתי משימה חדשה היא קיבלה **ID 4**. כלומר גם המונה של הטבלה שוחזר נכון, ואין התנגשות עם ID קיים.

## בעיות שנתקלנו בהן

### 1. MinIO כבר לא זמין
התכנון היה MinIO, אבל ה-Image שלו כבר לא נמצא ב-Docker Hub. בדקתי חלופות, ובחרתי **SeaweedFS**: רישיון Apache-2.0, גרסה שיצאה יום קודם, וכ-36 אלף כוכבים ב-GitHub. לפני שכתבתי את ה-Chart, בדקתי ב-Docker שהוא באמת עובד עם ה-AWS CLI, וגם שהוא **דוחה מפתח שגוי**.

### 2. ‏`permission denied` על הדיסק (שוב!)
SeaweedFS קרס עם `mkdir /data/m9333: permission denied`. זו **אותה בעיה כמו עם Postgres בשלב 2**: ב-minikube עם כמה שרתים, תיקיית הדיסק נוצרת בבעלות root, ו-`fsGroup` לא חל עליה. פתרתי באותה דרך ש-Bitnami פותרים: init container קטן שרץ כ-root **רק** כדי לשנות בעלות (`chown`, עם capability אחת בלבד, `CHOWN`), ויוצא. השרת עצמו רץ כמשתמש רגיל.

### 3. flag שגוי
ניסיתי לכבות טלמטריה עם `-telemetry=false`, והשרת קרס עם `flag provided but not defined`. בלוג הוא הדפיס את כל ה-flags, ומצאתי שהשם הנכון הוא `-master.telemetry=false`. **לקח:** לקרוא את הלוג **מההתחלה**. השגיאה האמיתית הייתה בשורה הראשונה, לפני רשימת העזרה הארוכה.

## איך מריצים

```bash
# פעם אחת: מפתחות אקראיים לאחסון המקומי (באותו Secret בשני ה-namespaces)
kubectl create namespace storage
kubectl create secret generic backup-s3-credentials -n storage \
  --from-literal=AWS_ACCESS_KEY_ID=<key> --from-literal=AWS_SECRET_ACCESS_KEY=<secret>
kubectl create secret generic backup-s3-credentials -n production \
  --from-literal=AWS_ACCESS_KEY_ID=<key> --from-literal=AWS_SECRET_ACCESS_KEY=<secret>

helmfile -e local sync                                  # מתקין גם את s3-local ואת ה-CronJobs

kubectl get cronjob -n production                       # database-backup, database-restore
bash tests/backup-restore-test.sh                       # תרגיל אסון מלא
```

## שאלות ראיון – שלב 5

<details><summary><b>1. איך מגבים את ה-DB בפרויקט?</b></summary>

CronJob ב-Kubernetes שרץ כל יום ב-02:00. יש בו שני קונטיינרים: הראשון מריץ `pg_dump` ובודק שהקובץ תקין, והשני מעלה אותו ל-S3 עם ה-AWS CLI. הקבצים נקראים לפי תאריך ושעה. ב-AWS יש ל-bucket כללי lifecycle (‏IA, ‏Glacier, מחיקה אחרי 90 יום).
</details>

<details><summary><b>2. איך יודעים שהגיבוי באמת עובד?</b></summary>

בשתי דרכים:
1. **תרגיל שחזור אוטומטי** שרץ בכל push ב-CI: כותב נתונים, מגבה, מוחק הכל, משחזר ובודק שהכל חזר.
2. **התראות ב-Prometheus:** אם Job נכשל, או אם לא היה גיבוי מוצלח ב-26 שעות.

גיבוי שלא בדקת שאפשר לשחזר ממנו הוא לא גיבוי.
</details>

<details><summary><b>3. איך מחזירים את ה-DB מגיבוי?</b></summary>

פקודה אחת: `kubectl create job restore-now --from=cronjob/database-restore`. ה-Job מוריד את הגיבוי האחרון מ-S3 ומריץ `pg_restore --clean --single-transaction`. אם צריך גיבוי מסוים ולא את האחרון, מגדירים את `backup.restoreFile`.
</details>

<details><summary><b>4. למה השחזור הוא CronJob מושבת ולא Job רגיל?</b></summary>

Job רגיל רץ מיד כשמתקינים אותו, ולא רוצים שחזור אוטומטי בכל `helm upgrade`. CronJob עם `suspend: true` הוא "תבנית": הוא מוגדר ב-Helm עם כל ההגדרות הנכונות (Secret, ‏S3, ‏affinity), ולא רץ לבד. מפעילים אותו עם `kubectl create job --from=cronjob/...`, כמו שמפעילים גיבוי ידני.
</details>

<details><summary><b>5. מה עושה `--single-transaction` ולמה זה חשוב?</b></summary>

כל השחזור רץ כטרנזקציה אחת: או שהכל מצליח, או שכלום לא משתנה. בלי זה, אם השחזור נכשל באמצע, נשארים עם DB חצי מחוק וחצי משוחזר, מצב גרוע יותר ממה שהיה לפני.
</details>

<details><summary><b>6. איך פוד הגיבוי מקבל הרשאה ל-S3 ב-AWS בלי לשמור מפתחות?</b></summary>

עם **IRSA**. ל-ServiceAccount של הגיבוי יש annotation עם ARN של IAM Role. ‏EKS מזריק לפוד טוקן, וה-AWS CLI מחליף אותו בהרשאה זמנית. ל-Role מותר רק לכתוב ולקרוא מה-bucket של הגיבויים (least privilege). מקומית, בלי AWS, משתמשים במפתחות מ-Secret.
</details>

<details><summary><b>7. מה זה RPO ו-RTO, ומה הם אצלך?</b></summary>

- **RPO** (Recovery Point Objective): כמה נתונים מוכנים לאבד. גיבוי יומי = עד 24 שעות של נתונים.
- **RTO** (Recovery Time Objective): כמה זמן לוקח לחזור לעבוד. אצלי השחזור לקח כמה שניות (DB קטן).

כדי לשפר את ה-RPO: גיבוי בתדירות גבוהה יותר, או **PITR** (Point-In-Time Recovery עם WAL archiving), שמאפשר לשחזר לכל רגע. ב-AWS אפשר גם RDS, שעושה את זה מובנה.
</details>

<details><summary><b>8. למה שומרים את הגיבוי ב-S3 ולא על הדיסק של ה-cluster?</b></summary>

כי אם ה-cluster, השרת או הדיסק נהרסים, גם הגיבוי נהרס איתם. גיבוי חייב להיות **במקום אחר** מהמקור. ‏S3 שומר כל קובץ בכמה מקומות (Availability Zones), ועם lifecycle הוא גם זול.
</details>

<details><summary><b>9. למה pg_dump ולא snapshot של הדיסק (EBS)?</b></summary>

שניהם לגיטימיים. ‏`pg_dump` הוא **לוגי**: קובץ קטן, נייד (אפשר לשחזר לכל Postgres, גם בסביבה אחרת), ואפשר לשחזר ממנו טבלה בודדת. snapshot של הדיסק מהיר יותר ל-DB גדול, אבל קשור ל-AWS ולגודל הדיסק. בפרויקט אמיתי הייתי משלב: snapshots יומיים, ו-pg_dump לגיבוי נייד.
</details>

<details><summary><b>10. למה השתמשת ב-SeaweedFS ולא ב-AWS S3 אמיתי?</b></summary>

כדי לבנות ולבדוק הכל בחינם, גם במחשב שלי וגם ב-CI. הוא מדבר ב-API של S3, אז הקוד זהה: ההבדל הוא רק `AWS_ENDPOINT_URL`. במעבר ל-AWS מורידים את המשתנה הזה ומוסיפים annotation של IRSA. בחרתי בו אחרי שגיליתי ש-MinIO כבר לא מפיץ Images חינמיים.
</details>

<details><summary><b>11. מה עוד היית משפר בגיבויים?</b></summary>

- **הצפנה:** ‏SSE-KMS על ה-bucket ב-AWS.
- **Object Lock / versioning:** כדי שגם מי שפרץ לחשבון לא יוכל למחוק גיבויים (הגנה מכופר).
- **עותק באזור אחר** (Cross-Region Replication), למקרה של נפילת אזור שלם.
- **PITR** לשיפור ה-RPO.
- **תרגיל שחזור תקופתי** ב-Production, ולא רק ב-CI.
</details>
