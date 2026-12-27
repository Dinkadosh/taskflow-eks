# שלב 2 – Kubernetes ו-Helm (על המחשב שלך)

> קודם ההסבר הפשוט, אחר כך הפרטים, ובסוף שאלות ראיון.

## ההסבר הכי פשוט

בשלב 1 ארזנו את האפליקציה ב-3 קופסאות (קונטיינרים) והרצנו אותן עם docker-compose על מחשב אחד.

**הבעיה:** בעולם האמיתי יש הרבה שרתים. מי מחליט איזו קופסה רצה על איזה שרת? מי מרים קופסה שנפלה? מי מוסיף קופסאות כשיש עומס?
**התשובה: Kubernetes** – "מנהל העבודה" של הקופסאות.

**בעיה שנייה:** כדי להריץ אפליקציה ב-Kubernetes צריך הרבה קבצי YAML (Deployment, Service, ConfigMap...). לכל שירות, ולכל סביבה (dev/prod) – זה מתפוצץ.
**התשובה: Helm** – "מנהל חבילות" ל-Kubernetes (כמו `yum`/`apt`, כמו שלמדנו בקורס). אורזים את כל קבצי ה-YAML של שירות ל**Chart** אחד, עם **values.yaml** שבו משנים רק מה שצריך.

| מושג | במילים פשוטות |
|---|---|
| **Chart** | חבילה: כל קבצי ה-YAML של שירות אחד, כתבנית |
| **values.yaml** | "הטופס" – הערכים שממלאים בתבנית (כמה עותקים, איזה image...) |
| **Release** | התקנה של Chart בפועל בתוך ה-cluster (`helm install frontend ...`) |
| **templates/** | קבצי ה-YAML עם "חורים" `{{ }}` שממולאים מה-values |

## מה בנינו

### 1. cluster מקומי עם minikube (כמו בקורס)
3 "שרתים" (nodes) בתוך Docker על המחשב שלך – מדמה את מה שיהיה ב-AWS:

```
┌─────────── taskflow ──────────┐  ┌───────── taskflow-m02 ─────────┐  ┌──────── taskflow-m03 ────────┐
│ role=app                      │  │ role=app                       │  │ role=db   🚫 taint            │
│ frontend, backend             │  │ frontend, backend              │  │ database (PostgreSQL)        │
└───────────────────────────────┘  └────────────────────────────────┘  └──────────────────────────────┘
```

### 2. הפרדת שרתים – Labels, Taints, Tolerations, Affinity
(כל אלה שיעורים בקורס Kubernetes.)

**אנלוגיה: חדר שרתים עם שלט "כניסה לצוות DB בלבד".**

| כלי | מה הוא עושה | אנלוגיה |
|---|---|---|
| **Label** `role=db` | מדבקה על השרת | שם החדר על הדלת |
| **Taint** `workload=database:NoSchedule` | **דוחה** כל פוד שאין לו אישור | שלט "כניסה אסורה" |
| **Toleration** (רק על ה-DB) | "אישור כניסה" לשרת עם ה-taint | כרטיס עובד |
| **Node Affinity** | **מושך** פוד לשרת עם label מסוים | "אני רוצה לשבת בחדר הזה" |

**למה צריך גם Toleration וגם Affinity ל-DB?**
- Toleration לבד = ה-DB **מורשה** להיכנס לשרת ה-DB, אבל יכול גם לנחות על שרת אפליקציה.
- Affinity לבד = ה-DB **רוצה** את שרת ה-DB, אבל ה-taint חוסם אותו.
- **שניהם ביחד** = ה-DB רץ **רק** על שרת ה-DB, ואף אחד אחר לא נכנס לשם.

**required מול preferred:**
- ה-DB: `required` – חוק נוקשה. מסד נתונים לא רץ על שרת אפליקציה אף פעם.
- Frontend/Backend: `preferred` – העדפה. אם שרתי האפליקציה מלאים, עדיף שהפוד ירוץ במקום אחר מאשר שיחכה (בהמשך Karpenter יוסיף שרתים).

**הוכחה שזה עובד** (עשינו את זה):
```
kubectl get pods -n production -o wide
database-postgresql-0   taskflow-m03   ← שרת DB
backend-...             taskflow-m02   ← שרת אפליקציה
frontend-...            taskflow       ← שרת אפליקציה
```
ופוד "רגיל" שניסה להגיע לשרת ה-DB נתקע ב-`Pending` עם ההודעה `untolerated taint` ✅

### 3. שלושה Charts – תיקיית `charts/`

**Frontend ו-Backend – Charts שכתבנו בעצמנו** (במבנה של `helm create`, כמו בשיעור Helm):

| קובץ | מה יוצר | הערות |
|---|---|---|
| `deployment.yaml` | הפודים עצמם | image, מספר עותקים, probes, משאבים, affinity |
| `service.yaml` | כתובת פנימית קבועה לפודים | ClusterIP – נגיש רק מתוך ה-cluster |
| `ingress.yaml` | כניסה מהאינטרנט | כבוי מקומית, יידלק ב-EKS עם ALB |
| `hpa.yaml` | סקיילינג אוטומטי | כבוי מקומית, יידלק בשלב 3 |
| `servicemonitor.yaml` | "Prometheus, תאסוף ממני מטריקות" | כבוי עד שלב 3 (צריך Prometheus מותקן) |
| `configmap.yaml` (backend) | הגדרות לא סודיות: כתובת DB, פורט, שם | |
| `_helpers.tpl` | קטעי קוד משותפים (שמות, labels) | כדי לא לכתוב אותו דבר 5 פעמים |
| `NOTES.txt` | הודעה שמודפסת אחרי התקנה | איך לגשת לשירות |

**Database – Chart עוטף (Wrapper) של Bitnami:**
לא כתבנו StatefulSet ל-PostgreSQL בעצמנו. ב-`Chart.yaml` הגדרנו את ה-Chart של Bitnami כ-**dependency**, וב-`values.yaml` רק שינינו ערכים מתחת למפתח `postgresql:`.
**למה?** Bitnami כבר פתרו: StatefulSet, דיסק (PVC), בדיקות בריאות, exporter למטריקות, אבטחה. "לא ממציאים את הגלגל" – ככה עובדים בחברות.

### 4. סיסמאות – אף פעם לא ב-Git
- ה-Backend וה-DB קוראים את הסיסמאות מ-Secret בשם `db-credentials`.
- **מקומית** יצרנו אותו ידנית עם `kubectl create secret` וסיסמאות אקראיות.
- **ב-EKS** (שלב 7) ExternalSecrets ייצור אותו אוטומטית מ-AWS Secrets Manager.
- ה-Charts רק **מפנים** לשם ה-Secret – הם לא מכילים אותו.

### 5. Default values = פיתוח, Production = קבצים נפרדים
כמו בתרגיל Helm של הקורס: ה-`values.yaml` של כל Chart מכיל ערכים לפיתוח מקומי (בלי Ingress, בלי HPA). ערכי Production (Ingress עם ALB, HPA, gp3) יהיו בתיקיית `values/` – בשלב 3 עם Helmfile.

### 6. בעיה אמיתית שנתקלנו בה (סיפור לראיון!)
**התסמין:** פוד ה-DB נכנס ל-`CrashLoopBackOff`.
**חקירה:** `kubectl describe pod` → הפוד רץ, אבל הקונטיינר קורס. `kubectl logs` → `mkdir: cannot create directory '/bitnami/postgresql/data': Permission denied`.
**הסיבה:** ב-minikube עם כמה nodes, תיקיית הדיסק המקומית נוצרת בבעלות `root`, אבל Postgres של Bitnami רץ כמשתמש רגיל (לא root – אבטחה!).
**הפתרון:** `volumePermissions.enabled: true` – אפשרות של Bitnami שמוסיפה init container שמתקן את הבעלות על התיקייה לפני ש-Postgres עולה. רק מקומית – ב-EKS עם דיסקי EBS זה לא נחוץ.
**עוד לקח:** אחרי `helm upgrade` הפוד השבור **לא הוחלף** – StatefulSet לא מחליף פוד שתקוע ב-CrashLoop. מחקנו אותו ידנית (`kubectl delete pod`), וה-StatefulSet יצר חדש עם התיקון.

## איך מריצים (מאפס)

> היום יש סקריפט אחד שעושה את הכל: `bash scripts/setup-local.sh` (שלב 8). הפקודות כאן מראות מה קורה בפנים, צעד אחרי צעד.

```powershell
# 1. cluster עם 3 nodes
minikube start -p taskflow --driver=docker --nodes 3 --cpus 2 --memory 3072

# 2. labels + taint (כמו בשיעור Taints and Tolerations)
kubectl label node taskflow taskflow-m02 role=app
kubectl label node taskflow-m03 role=db
kubectl taint node taskflow-m03 workload=database:NoSchedule

# 3. בניית images וטעינה ל-minikube
docker build -t taskflow-backend:1.2.0 app/backend
docker build -t taskflow-frontend:1.0.0 app/frontend
minikube -p taskflow image load taskflow-backend:1.2.0
minikube -p taskflow image load taskflow-frontend:1.0.0

# 4. namespace + secret (סיסמאות משלך - לא נשמרות ב-Git)
kubectl create namespace production
kubectl create secret generic db-credentials -n production --from-literal=username=app --from-literal=password=<PASSWORD> --from-literal=postgres-password=<ADMIN_PASSWORD>

# 5. בדיקה לפני התקנה (כמו בשיעור Helm)
helm dependency update charts/database
helm lint charts/frontend charts/backend charts/database
helm install database charts/database -n production --dry-run

# 6. התקנה בסדר הנכון: DB -> Backend -> Frontend
helm install database charts/database -n production --wait
helm install backend charts/backend -n production --wait
helm install frontend charts/frontend -n production --wait

# 7. בדיקה
kubectl get pods -n production -o wide
kubectl port-forward -n production svc/frontend 8080:80    # ואז http://localhost:8080
```

בשלב 3, Helmfile יחליף את שלב 6 בפקודה אחת: `helmfile sync`.

---

## שאלות ראיון – שלב 2

<details><summary><b>1. מה זה Helm ולמה השתמשת בו?</b></summary>

מנהל חבילות ל-Kubernetes. במקום לנהל עשרות קבצי YAML ידנית, אורזים אותם ל-Chart עם תבניות ו-values.
יתרונות: אותו Chart לכל הסביבות (רק values שונים), התקנה/שדרוג/rollback בפקודה אחת (`helm rollback`), והיסטוריית גרסאות לכל release.
</details>

<details><summary><b>2. מה ההבדל בין Chart, Release ו-values?</b></summary>

Chart = החבילה (תבנית). values = הערכים שממלאים בה. Release = התקנה בפועל של Chart ב-cluster. מאותו Chart אפשר ליצור כמה releases (למשל frontend-dev ו-frontend-prod).
</details>

<details><summary><b>3. למה השתמשת ב-Chart של Bitnami ל-DB ולא כתבת בעצמך?</b></summary>

Bitnami Chart כבר נבדק באלפי clusters: StatefulSet, PVC, probes, exporter למטריקות, הרצה כ-non-root. כתיבה מאפס = הרבה באגים שכבר נפתרו.
השתמשתי ב-**wrapper chart**: ה-Chart שלי מגדיר את Bitnami כ-dependency (נעול לגרסה ראשית 18), ומשנה רק את מה שצריך.
</details>

<details><summary><b>4. מה ההבדל בין Taint/Toleration ל-Node Affinity?</b></summary>

Taint נמצא על ה-**node** ו**דוחה** פודים. Toleration נמצא על ה-**pod** ומאפשר לו להתעלם מה-taint.
Node Affinity נמצא על ה-**pod** ו**מושך** אותו ל-nodes עם label מסוים.
Taint+Toleration = "מי **מורשה**", Affinity = "לאן **רוצים**". ל-DB צריך את שניהם כדי שירוץ רק שם, ושאף אחד אחר לא ירוץ שם.
</details>

<details><summary><b>5. למה required ל-DB ו-preferred לאפליקציה?</b></summary>

DB חייב בידוד (ביצועים, זיכרון, on-demand ולא spot) – אז חוק נוקשה. לאפליקציה – העדפה: אם שרתי האפליקציה מלאים, עדיף שהפוד ירוץ על node אחר מאשר שיישאר Pending ויפיל שירות.
</details>

<details><summary><b>6. מה ההבדל בין Deployment ל-StatefulSet?</b></summary>

Deployment לאפליקציות **stateless** – כל הפודים זהים, שמות אקראיים, אפשר להחליף כל אחד.
StatefulSet לאפליקציות **stateful** כמו DB – שם קבוע (`database-postgresql-0`), דיסק קבוע (PVC) שנשאר צמוד לפוד גם אחרי restart, וסדר עלייה/ירידה מסודר.
</details>

<details><summary><b>7. מה ההבדל בין ConfigMap ל-Secret? איפה שמת את הסיסמה?</b></summary>

ConfigMap להגדרות רגילות (כתובת DB, פורט). Secret למידע רגיש – מקודד ב-base64, ואפשר להגביל אליו גישה עם RBAC ולהצפין אותו ב-etcd.
הסיסמה ב-Secret `db-credentials`, וה-Chart רק **מפנה** אליו (`secretKeyRef`). הסיסמה לא נמצאת ב-Git ולא ב-values. ב-EKS היא תגיע מ-AWS Secrets Manager דרך ExternalSecrets.
</details>

<details><summary><b>8. איך ה-Frontend מוצא את ה-Backend בתוך ה-cluster?</b></summary>

דרך **Service** ו-**DNS** פנימי (CoreDNS – שיעור בקורס). ל-Service של ה-Backend קוראים `backend`, אז הכתובת היא `http://backend:8000`. ה-Service מאזן עומס בין כל הפודים של ה-Backend ומעדכן את עצמו כשפודים מתחלפים.
</details>

<details><summary><b>9. איך בודקים Chart לפני שמתקינים?</b></summary>

`helm lint` – בודק שגיאות ו-best practices. `helm template` / `helm install --dry-run` – מציג את ה-YAML הסופי בלי להתקין.
בנוסף השתמשתי ב-`required` בתבנית ה-HPA: אם חסר ערך חובה, ה-render נכשל עם הודעה ברורה (למשל `autoscaling.targetCPU is required`) במקום להתקין משהו שבור.
</details>

<details><summary><b>10. פוד ב-CrashLoopBackOff. מה אתה עושה?</b></summary>

1. `kubectl get pods` – רואים את הסטטוס ומספר ה-restarts.
2. `kubectl describe pod` – events: בעיית scheduling? image? probe?
3. `kubectl logs <pod>` (ועם `--previous` ללוג של הריצה הקודמת) – השגיאה של האפליקציה.
אצלי: ה-logs הראו `Permission denied` על תיקיית הדיסק. (ראה הסיפור בסעיף 6 למעלה.)
</details>

<details><summary><b>11. למה ה-replicas לא מוגדר ב-Deployment כש-HPA דלוק?</b></summary>

כי HPA "מחזיק" את מספר העותקים. אם גם ה-Deployment מגדיר `replicas`, כל `helm upgrade` יחזיר את המספר לערך הקבוע ויבטל את מה שה-HPA קבע. לכן התבנית משמיטה את `replicas` כש-`autoscaling.enabled: true`.
</details>

<details><summary><b>12. מה עושה ה-annotation `checksum/config` ב-Deployment של ה-Backend?</b></summary>

שינוי ב-ConfigMap לא מאתחל פודים אוטומטית – הם ממשיכים עם הערכים הישנים. ה-annotation מכיל hash של ה-ConfigMap; כשה-ConfigMap משתנה, ה-hash משתנה, ה-Deployment "משתנה", ו-Kubernetes עושה rolling update עם הערכים החדשים.
</details>

<details><summary><b>13. למה ה-Frontend Pod מראה 2/2?</b></summary>

יש בו שני קונטיינרים (Multi-Container Pod – שיעור בקורס): Nginx עצמו, ו-**sidecar** של `nginx-prometheus-exporter` שקורא את דף הסטטוס של Nginx ומתרגם אותו למטריקות ל-Prometheus. אותו דבר ב-DB: Postgres + postgres-exporter.
</details>
