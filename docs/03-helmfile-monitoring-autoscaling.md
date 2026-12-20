# שלב 3 – Helmfile, ניטור (Prometheus + Grafana) וסקיילינג אוטומטי (HPA + VPA)

## ההסבר הכי פשוט

בשלב 2 היו לנו 3 Charts, והתקנו כל אחד בפקודה נפרדת, בסדר הנכון, בזיכרון. בשלב 3 הוספנו עוד 3 (ניטור, metrics-server, VPA) – 6 התקנות. זה לא מחזיק.

| בעיה | פתרון | אנלוגיה |
|---|---|---|
| 6 התקנות, בסדר מסוים, בפקודות נפרדות | **Helmfile** – קובץ אחד, פקודה אחת | `docker-compose.yml` – אבל ל-Helm Charts |
| "האפליקציה איטית/נופלת – איך יודעים?" | **Prometheus** אוסף מספרים, **Grafana** מציג גרפים, **Alertmanager** מתריע | לוח מחוונים + נורת אזהרה ברכב |
| יש עומס – צריך עוד פודים | **HPA** – מוסיף/מוריד פודים לפי CPU וזיכרון | עוד קופות פתוחות בסופר כשיש תור |
| כמה CPU/זיכרון לבקש לכל פוד? | **VPA** – ממליץ על הגודל הנכון | יועץ שאומר "הקופאי שלך צריך שולחן גדול יותר" |

## 1. Helmfile – פקודה אחת להכל

הקובץ [helmfile.yaml.gotmpl](../helmfile.yaml.gotmpl) מגדיר את כל 6 ה-releases:

```
platform:      kube-prometheus-stack   metrics-server   vpa
                         │                                 │
                         └────────────── needs ────────────┘
                                         ▼
application:                         database  ──needs──►  backend  ──needs──►  frontend
```

- **`needs:`** = סדר התקנה. ה-DB מחכה ל-Prometheus ול-VPA (כי הוא יוצר אובייקטים מסוג ServiceMonitor ו-VPA, שלא קיימים לפני שהם מותקנים). ה-Backend מחכה ל-DB, ה-Frontend ל-Backend.
- **סביבות (`-e local` / `-e production`)** – אותם Charts, ערכים שונים:

```
values/
├── frontend.yaml, backend.yaml, ...   ← משותף לכל הסביבות (HPA, ניטור דלוקים)
├── local/                              ← רק ל-minikube
│   └── metrics-server.yaml
└── production/                         ← רק ל-EKS
    ├── database.yaml                   (דיסק gp3)
    └── kube-prometheus-stack.yaml      (10Gi לנתוני Prometheus)
```

- **למה `.gotmpl`?** בגרסה 1 של Helmfile, רק קובץ עם הסיומת הזו עובר רינדור של תבניות. אנחנו צריכים את זה בשביל `{{ .Environment.Name }}` בנתיבי ה-values.

**הפקודות:**
```powershell
helmfile -e local lint      # בדיקת כל ה-Charts
helmfile -e local diff      # מה ישתנה? (כמו git diff - לפני שמשנים משהו)
helmfile -e local sync      # התקנה/עדכון של הכל
helmfile -e local destroy   # מחיקת הכל
```

## 2. ניטור – Prometheus, Grafana, Alertmanager

**איך זה עובד (pull):**
```
backend /metrics  ◄──┐
frontend exporter ◄──┼── Prometheus שואל כל 30 שניות ──► שומר 7 ימים ──► Grafana מציג גרפים
postgres exporter ◄──┘                                    │
                                                          └──► חוקי התראה ──► Alertmanager
```

**ServiceMonitor** – הדרך להגיד ל-Prometheus "תאסוף ממני". כל Chart יוצר אחד משלו. במקום לערוך קובץ הגדרות מרכזי של Prometheus, כל שירות "נרשם" בעצמו (זה ה-**Prometheus Operator**).

**הפח הכי מפורסם (שאלת ראיון!):** כברירת מחדל Prometheus מתעלם מ-ServiceMonitors שאין עליהם את ה-label של ה-release שלו, **בשקט, בלי שגיאה**. לכן ב-values הגדרנו:
```yaml
serviceMonitorSelectorNilUsesHelmValues: false   # תמצא ServiceMonitors בכל מקום
ruleSelectorNilUsesHelmValues: false             # אותו דבר לחוקי התראה
```

**מה רואים בכל דשבורד** (נטענים אוטומטית מ-ConfigMap, שורדים restart של Grafana):

| דשבורד | גרפים |
|---|---|
| Backend | בקשות לשנייה לפי סטטוס, אחוז שגיאות, זמן תגובה p50/p95/p99, בקשות פעילות |
| Frontend | בקשות לשנייה, חיבורים פעילים |
| Database | DB למעלה?, גודל DB, חיבורים, טרנזקציות לשנייה, מילוי הדיסק |

**p95 = 0.2 שניות** פירושו: 95% מהבקשות חזרו תוך 0.2 שניות. ממוצע מסתיר בעיות; percentiles מראים מה המשתמשים האיטיים חווים.

**התראות (PrometheusRule):**

| התראה | מתי |
|---|---|
| BackendHighErrorRate | יותר מ-5% מהבקשות נכשלו (5xx) ברציפות 5 דקות |
| BackendDown | אף פוד Backend לא עונה 2 דקות |
| PostgresDown | ה-DB לא עונה 2 דקות |
| PostgresDiskAlmostFull | הדיסק של ה-DB מלא ביותר מ-85% |

**למה `for: 5m`?** כדי לא להעיר אנשים בגלל קפיצה של 10 שניות. רק בעיה שנמשכת.

**מה כיבינו ולמה:** kube-controller-manager, scheduler, etcd, kube-proxy. ב-EKS אמזון מנהלת אותם ואין לנו גישה אליהם, אז Prometheus היה מציג אותם כ"נפלו" ושולח התראות שווא.

**סיסמת Grafana** – מ-Secret (`grafana-admin`), לא בקובץ. מקומית יצרנו ידנית; ב-EKS – ExternalSecrets.

## 3. HPA – סקיילינג אופקי (עוד פודים)

```
עומס ↑ → CPU > 70% מה-request → HPA מוסיף פודים (עד 10)
עומס ↓ → אחרי 5 דקות שקטות → HPA מוריד פודים (עד 2)
```

- **metrics-server** – מודד CPU וזיכרון של כל פוד. בלעדיו HPA עיוור (רואים `<unknown>`).
- **למה חובה `resources.requests`?** HPA מחשב אחוזים **מה-request**. בלי request אין ממה לחשב.
- **Anti-flapping:** מוסיפים אחרי 60 שניות של עומס, מורידים רק אחרי 300 שניות של שקט. אחרת הפודים "קופצים" למעלה ולמטה כל הזמן.

**ההוכחה (בדיקת עומס אמיתית שהרצנו, `tests/load-test.yaml`):**
```
  0s   cpu:   3%/70%   replicas: 2
 50s   cpu: 440%/70%   replicas: 2     ← עומס, מחכה 60 שניות (anti-flapping)
100s   cpu: 373%/70%   replicas: 7     ← HPA התחיל להוסיף
125s   cpu: 138%/70%   replicas: 10    ← הגיע למקסימום
```
וכל 10 הפודים נחתו רק על שרתי האפליקציה – אף אחד לא על שרת ה-DB (ה-taint משלב 2 עובד).

**מה היה קורה ב-EKS?** 10 פודים לא היו נכנסים על 2 שרתים → פודים ב-Pending → **Karpenter** (שלב 5) מוסיף שרת. סקיילינג בשתי רמות: פודים (HPA) ושרתים (Karpenter).

## 4. VPA – סקיילינג אנכי (גודל הפוד)

VPA מסתכל על השימוש האמיתי לאורך זמן וממליץ כמה CPU/זיכרון לבקש.

**למה במצב `Off` (רק המלצות)?**
1. **HPA ו-VPA ביחד על CPU = מלחמה.** HPA אומר "CPU גבוה, תוסיף פודים". VPA אומר "CPU גבוה, תגדיל את ה-request". שינוי ה-request משנה את האחוז ש-HPA רואה, ושניהם מגיבים אחד לשני בלי סוף.
2. במצבים האחרים VPA **מאתחל פודים** כדי לשנות להם גודל. ל-DB זה לא מקובל.

**התהליך:** נותנים לאפליקציה לרוץ, קוראים `kubectl describe vpa`, ומעדכנים ידנית את `resources` ב-values. שינוי שעובר דרך Git ו-review – לא קסם אוטומטי.

**מה ראינו:** אחרי 5 דקות (כולל בדיקת העומס) VPA המליץ ל-Backend על 247m CPU (ביקשנו 100m), וה-upper bound היה ענק. **לא שינינו כלום** – 5 דקות עם בדיקת עומס זה לא מייצג. צריך לפחות 10 דקות של תעבורה רגילה.

התקנו רק את ה-**recommender** של VPA (בלי updater ו-admission controller) – כי במצב Off רק הוא נחוץ.

## 5. בעיות שנתקלנו בהן

1. **`{{ }}` בתוך הערה** – כתבתי בהערה ב-helmfile את המחרוזת `{{ }}`, ו-Helmfile ניסה להריץ אותה כתבנית ונכשל (`missing value for command`). **לקח:** בקובץ תבנית, גם הערות עוברות רינדור.
2. **BOM ב-PowerShell** – `Set-Content -Encoding utf8` ב-PowerShell 5.1 מוסיף תו נסתר (BOM) בתחילת הקובץ. ב-YAML זה יכול לשבור דברים. כתבתי את הקבצים מחדש בלי BOM.
3. **אחסון של Prometheus מקומית** – אותה בעיית הרשאות דיסק כמו ב-DB בשלב 2. מקומית Prometheus שומר בזיכרון (emptyDir); ב-EKS יש לו 10Gi על gp3 (`values/production/`).

## איך מריצים

```powershell
# פעם ראשונה בלבד: namespaces + סודות (ב-EKS – ExternalSecrets יעשה את זה)
kubectl create namespace monitoring
kubectl create secret generic grafana-admin -n monitoring --from-literal=admin-user=admin --from-literal=admin-password=<PASSWORD>
# (db-credentials ב-production – כמו בשלב 2)

helmfile -e local sync

# Grafana:    kubectl port-forward -n monitoring svc/kube-prometheus-stack-grafana 3000:80        → http://localhost:3000
# Prometheus: kubectl port-forward -n monitoring svc/kube-prometheus-stack-prometheus 9090:9090   → Status → Targets
# סיסמת Grafana:
kubectl get secret grafana-admin -n monitoring -o jsonpath="{.data.admin-password}"   # base64

# בדיקת עומס
kubectl apply -f tests/load-test.yaml
kubectl get hpa -n production -w
kubectl delete -f tests/load-test.yaml
```

---

## שאלות ראיון – שלב 3

<details><summary><b>1. מה זה Helmfile ולמה לא מספיק Helm?</b></summary>

Helm מתקין Chart אחד. Helmfile מנהל את **כל** ה-releases בקובץ אחד: סדר התקנה (`needs`), סביבות (local/production), גרסאות נעולות, ו-`diff` לפני שינוי. במקום 6 פקודות בסדר שצריך לזכור – `helmfile sync`. וזה הכל ב-Git, אז כל שינוי בקלאסטר עובר code review.
</details>

<details><summary><b>2. מה ההבדל בין helmfile sync ל-helmfile apply?</b></summary>

`sync` מתקין/מעדכן הכל. `apply` מריץ קודם `diff` ומעדכן רק releases שיש בהם שינוי – מתאים ל-CI/CD. תמיד כדאי להריץ `diff` לפני כדי לראות מה ישתנה.
</details>

<details><summary><b>3. איך Prometheus יודע מאיפה לאסוף מטריקות?</b></summary>

דרך **ServiceMonitor** – אובייקט Kubernetes שאומר "תאסוף מה-Service עם ה-labels האלה, בפורט הזה, בנתיב הזה". ה-Prometheus Operator מוצא את כל ה-ServiceMonitors ומעדכן את ההגדרות של Prometheus אוטומטית. Prometheus עובד ב-**pull**: הוא פונה לשירותים, לא הם אליו.
</details>

<details><summary><b>4. הוספת ServiceMonitor ו-Prometheus לא אוסף ממנו. מה בודקים?</b></summary>

1. **`serviceMonitorSelectorNilUsesHelmValues`** – אם `true` (ברירת מחדל), Prometheus מתעלם מ-ServiceMonitors בלי ה-label של ה-release שלו. אצלי זה `false`.
2. ה-`selector` ב-ServiceMonitor תואם ל-labels של ה-Service?
3. שם ה-port ב-ServiceMonitor תואם לשם ה-port ב-Service?
4. ב-UI של Prometheus: Status → Targets – האם ה-target מופיע, ומה השגיאה.
</details>

<details><summary><b>5. מה ההבדל בין HPA ל-VPA? למה לא שניהם על CPU?</b></summary>

HPA = **יותר** פודים. VPA = פודים **גדולים** יותר (CPU/זיכרון).
אם שניהם מגיבים ל-CPU, הם "נלחמים": VPA מגדיל request → האחוז ש-HPA רואה יורד → HPA מוריד פודים → העומס לכל פוד עולה → וחוזר חלילה. לכן VPA אצלי ב-`Off` – רק המלצות, ואני מעדכן ידנית.
</details>

<details><summary><b>6. למה HPA מראה `<unknown>`?</b></summary>

אין לו נתונים: metrics-server לא מותקן/לא עובד, או שלפוד אין `resources.requests` (אין ממה לחשב אחוזים). אחרי התקנה זה גם נורמלי לדקה הראשונה.
</details>

<details><summary><b>7. מה זה behavior / stabilizationWindow ב-HPA?</b></summary>

הגנה מ-**flapping** (קפיצות למעלה ולמטה). אצלי: מוסיפים פודים רק אחרי 60 שניות של עומס, ומורידים רק אחרי 5 דקות של שקט. ראינו את זה בבדיקת העומס: CPU הגיע ל-440% וה-HPA חיכה לפני שהתחיל להוסיף.
</details>

<details><summary><b>8. איך בדקת שה-HPA עובד?</b></summary>

הרצתי Job עם 6 פודים ששולחים בקשות ל-Backend בלולאה. CPU עלה ל-440% מהיעד, ותוך כ-2 דקות ה-HPA הגדיל מ-2 ל-10 פודים (המקסימום). ב-`kubectl get events` רואים את כל שלבי ה-rescale ואת הסיבה: "cpu resource utilization above target".
</details>

<details><summary><b>9. מה ההבדל בין metrics-server ל-Prometheus? למה צריך את שניהם?</b></summary>

metrics-server מחזיק רק את המצב **הנוכחי** של CPU/זיכרון, בזיכרון. הוא משרת את HPA ואת `kubectl top`.
Prometheus שומר **היסטוריה** (7 ימים אצלי) של כל מטריקה שנרצה – בקשות, שגיאות, latency, DB – בשביל דשבורדים והתראות.
</details>

<details><summary><b>10. מה זה p95 / p99 ולמה לא ממוצע?</b></summary>

p95 = 95% מהבקשות מהירות יותר מהמספר הזה. ממוצע מסתיר בעיות: אם 99 בקשות לוקחות 10ms ואחת 5 שניות, הממוצע נראה טוב אבל משתמש אחד מכל מאה סובל. p99 מראה בדיוק אותו.
</details>

<details><summary><b>11. למה ההתראה מחכה 5 דקות (`for: 5m`)?</b></summary>

כדי למנוע **alert fatigue** – התראות על קפיצות של שניות שמתקנות את עצמן. אם מעירים מהנדס בלילה על כל קפיצה, הוא יתחיל להתעלם מהתראות. התראה צריכה להיות על בעיה אמיתית שנמשכת.
</details>

<details><summary><b>12. איך הדשבורדים שורדים restart של Grafana?</b></summary>

הם לא נשמרים ב-Grafana עצמו אלא ב-**ConfigMap** (עם label `grafana_dashboard: "1"`) שנוצר מה-Chart. sidecar ליד Grafana מחפש ConfigMaps עם ה-label הזה וטוען אותם. הדשבורד נמצא ב-Git, עובר code review, וחוזר אוטומטית בכל התקנה – "Dashboards as Code".
</details>

<details><summary><b>13. למה כיבית ניטור של etcd, scheduler ו-controller-manager?</b></summary>

ב-EKS ה-control plane מנוהל ע"י AWS ואין לנו גישה אליו. Prometheus היה מנסה לאסוף מהם, נכשל, מציג אותם כ-down ושולח התראות שווא. מכבים את מה שאי אפשר לנטר כדי שההתראות יישארו אמינות.
</details>
