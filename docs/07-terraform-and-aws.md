# שלב 7 – Terraform ל-AWS (כתוב ונבדק, לא הורץ)

## ההסבר הכי פשוט

עד עכשיו הכל רץ על המחשב שלך. כדי להריץ את אותו פרויקט ב-AWS צריך קודם **לבנות את התשתית**: רשת, שרתים, Kubernetes, דלי S3 והרשאות.

אפשר ללחוץ על כפתורים ב-AWS Console, אבל אז:
- אי אפשר לדעת מה בדיוק נבנה ולמה.
- אי אפשר לבנות את אותו דבר שוב בדיוק (סביבת staging, אזור אחר).
- אין היסטוריה ואין code review.

**Terraform = תשתית כקוד (IaC).** כותבים בקבצים *מה* צריך להיות ב-AWS, ו-Terraform בונה את זה. אותו קוד = אותה תשתית, בכל פעם.

> **אנלוגיה:** תוכנית של אדריכל. לא בונים בית "מהראש", אלא לפי שרטוט. רוצים עוד בית זהה? משתמשים באותו שרטוט.

**ההחלטה שלנו:** להישאר בחינם. לכן הקוד **כתוב ונבדק** (`terraform validate`, סריקת אבטחה ב-CI), אבל **לא הורץ** (`terraform apply` עולה כסף). בראיון אומרים את זה בכנות.

## מה הקוד בונה

| קובץ | מה בונה | קשר לקורס |
|---|---|---|
| `versions.tf` | גרסאות Terraform וה-provider של AWS, תגיות לכל משאב | התקנה ו-provider |
| `variables.tf` | כל מה שאפשר לשנות: אזור, גרסה, סוגי שרתים | **Terraform Variables** |
| `data.tf` | קורא מידע קיים: אזורי זמינות, מספר החשבון | **Terraform Data Source** |
| `vpc.tf` | רשת: VPC, ‏subnets ציבוריים ופרטיים, NAT | **Creating VPC and Subnet** |
| `eks.tf` | ‏cluster של EKS עם שרתי app ושרת db עם taint | **Terraform Modules** |
| `backups.tf` | דלי S3 לגיבויים עם lifecycle, והרשאה לגיבוי | משאבים רגילים (resources) |
| `secrets.tf` | סיסמת ה-DB ב-AWS Secrets Manager | |
| `dns.tf` | הרשאה ל-ExternalDNS לכתוב ב-Route53 | |
| `karpenter.tf` | מה ש-Karpenter צריך ב-AWS: הרשאות ותור הודעות | |
| `outputs.tf` | מה מודפס בסוף: שם ה-cluster, ARNs | |

### הרשת (VPC)

```
VPC 10.0.0.0/16 (שני אזורי זמינות)
├── public subnets   ← Load Balancers + NAT Gateway (יש להם יציאה ישירה לאינטרנט)
└── private subnets  ← כל שרתי EKS (בלי IP ציבורי, יוצאים החוצה דרך NAT)
```

- **למה שני אזורי זמינות (AZ)?** אם מרכז נתונים אחד נופל, השני ממשיך.
- **למה השרתים ב-private?** אף אחד מהאינטרנט לא יכול לפנות אליהם ישירות. רק דרך Load Balancer.
- **NAT Gateway אחד ולא שניים:** חוסך כ-32$ בחודש. המחיר: אם ה-AZ שלו נופל, השרתים מאבדים יציאה לאינטרנט. החלטה מודעת לפרויקט, לא לבנק.

### ה-cluster (EKS)

אותה חלוקה כמו ב-minikube, רק בענן:
- **node group בשם `app`:** ‏2 עד 4 שרתים, label ‏`role=app`.
- **node group בשם `db`:** שרת אחד, label ‏`role=db`, ו-taint ‏`workload=database:NoSchedule`.

**לכן ה-Charts עובדים בלי שינוי.** הם כבר מחפשים בדיוק את ה-labels וה-taint האלה.

### הגיבויים (S3)

| מה | למה |
|---|---|
| חסימת גישה ציבורית | אף אחד מבחוץ לא קורא גיבויים |
| הצפנה (AES-256) | גם אם מישהו גונב דיסק ב-AWS, אין לו את הנתונים |
| **Lifecycle:** אחרי 30 יום ל-Standard-IA, אחרי 60 ל-Glacier, אחרי 90 מחיקה | הדרישה מהקורס. גיבוי ישן כמעט אף פעם לא נקרא, אז שומרים אותו באחסון זול |
| **IRSA** לפוד הגיבוי: רק `PutObject` ו-`GetObject`, רק בתיקייה `postgres/`, בלי מחיקה | **Least privilege**. גם אם הפוד נפרץ, אי אפשר למחוק את הגיבויים |

### IRSA: הרשאות בלי מפתחות

מקומית, פוד הגיבוי מקבל מפתחות מ-Secret. ב-AWS אין מפתחות בכלל:
1. ל-ServiceAccount של הפוד יש annotation עם ARN של IAM Role.
2. AWS בודק שהפוד הוא באמת ה-ServiceAccount הזה (דרך OIDC של ה-cluster).
3. הפוד מקבל הרשאה **זמנית**, רק למה שה-Role מתיר.

השתמשנו בזה ל-4 דברים: גיבוי, ExternalSecrets, ExternalDNS, ומנהל הדיסקים (EBS CSI).

## החלקים שבתוך ה-cluster (רק ב-production)

Terraform בונה את התשתית וההרשאות. את הכלים עצמם מתקין **Helmfile**, בסביבת `production` בלבד:

| Release | מה עושה |
|---|---|
| **external-secrets** | מעתיק את סיסמת ה-DB מ-Secrets Manager ל-Secret בשם `db-credentials`, אותו שם כמו מקומית. מתעדכן כל שעה |
| **external-dns** | כשיש Ingress עם hostname, יוצר רשומה ב-Route53. ‏`upsert-only`: לא מוחק רשומות שלא הוא יצר |
| **karpenter** | כשפודים תקועים ב-Pending, מוסיף שרת EC2. מוחק שרתים ריקים כדי לחסוך |
| **platform-aws** (Chart שלנו) | ‏StorageClass ‏gp3, ה-ExternalSecret, וה-NodePool של Karpenter |

**HPA מול Karpenter:** HPA מוסיף **פודים**. כשאין להם מקום, Karpenter מוסיף **שרתים**. זה זוג.

## סריקת אבטחה מצאה בעיה

Trivy (אותו כלי שסורק את ה-Images) יודע לסרוק גם Terraform. הוא מצא 4 דברים:

| ממצא | מה עשינו |
|---|---|
| **ה-API של Kubernetes פתוח לכל האינטרנט (0.0.0.0/0)** | **תוקן.** משתנה חובה `api_allowed_cidrs` עם ה-IP שלך בלבד. כלל validation חוסם 0.0.0.0/0. בדקתי שהוא באמת חוסם |
| ה-API ציבורי (לא רק פרטי) | מקובל: אין VPN, והגישה מוגבלת ל-IP שלך ודורשת הרשאת IAM |
| השרתים יכולים לצאת לכל מקום | מקובל: הם צריכים להוריד Images. כניסה מבחוץ אין |
| הצפנה בלי מפתח KMS משלנו | מקובל: ההצפנה קיימת. מפתח משלנו עולה כסף ומתאים למידע רגיש מאוד |

ההחלטות האלה כתובות בקובץ `.trivyignore`, **עם סיבה לכל אחת**. התעלמות בלי סיבה = הסתרת בעיה.

## איך מריצים את זה (כשיהיה חשבון AWS)

```bash
cd infra/terraform
cp example.tfvars terraform.tfvars        # לשים את ה-IP שלך ב-api_allowed_cidrs
terraform init
terraform plan                            # מה ייבנה (לקרוא לפני apply!)
terraform apply                           # ~15-20 דקות
$(terraform output -raw configure_kubectl)

# להעתיק את הערכים מ-terraform output ל-values/production/*.yaml (<ACCOUNT_ID> וכו')
helmfile -e production sync

# בסוף - למחוק הכל כדי לא לשלם:
helmfile -e production destroy
terraform destroy
```

**עלות משוערת:** בערך 0.30$ לשעה כשהכל רץ (control plane, ‏3 שרתים t3.medium, ‏NAT). כמה שעות של הדגמה = כמה דולרים. **הכי חשוב: `terraform destroy` בסוף.**

## מה הבדיקות ב-CI עושות

Job חדש ב-Pipeline, **בלי שום גישה ל-AWS**:
1. `terraform fmt -check`: הקוד מסודר.
2. `terraform init -backend=false`: מוריד providers ו-modules, בלי state.
3. `terraform validate`: הקוד תקין: שמות, סוגים, הפניות בין משאבים.
4. **Trivy config**: אין בעיות אבטחה (חוץ מאלה שבקובץ ה-ignore, עם סיבה).

**מה זה לא בודק:** אם AWS באמת יקבל את זה (שמות תפוסים, מכסות, גרסת Kubernetes שכבר לא נתמכת). את זה רק `plan` ו-`apply` אמיתיים מגלים.

## המשפט לראיון

> "כתבתי Terraform שבונה את כל התשתית ב-AWS: ‏VPC עם subnets פרטיים, ‏EKS עם node group לאפליקציה ו-node group מבודד ל-DB, ‏S3 לגיבויים עם lifecycle, ו-IRSA כך שאין מפתחות AWS בתוך ה-cluster. הקוד עובר validate וסריקת אבטחה ב-CI. הסריקה מצאה שה-API פתוח לכל האינטרנט, ותיקנתי. לא הרצתי apply כדי לא לשלם, אבל כל ה-Helm values ל-production מוכנים."

## שאלות ראיון

<details><summary><b>1. מה זה Terraform ולמה לא ללחוץ בקונסול?</b></summary>

תשתית כקוד. הקוד ב-Git: יש היסטוריה, code review, ואפשר לבנות את אותה תשתית שוב בדיוק. בקונסול אין תיעוד, ושום דבר לא חוזר על עצמו באותה צורה.
</details>

<details><summary><b>2. מה זה state, ולמה שומרים אותו ב-S3?</b></summary>

הקובץ שבו Terraform זוכר מה הוא בנה, כדי לדעת מה לשנות בפעם הבאה. מקומית הוא אצל אחד האנשים בלבד. ב-S3 כל הצוות משתמש באותו state, ו-locking מונע מ-2 אנשים להריץ apply ביחד. בקוד שלי ה-backend מוכן בהערה.
</details>

<details><summary><b>3. מה ההבדל בין plan ל-apply?</b></summary>

plan מראה מה **ישתנה** (יתווסף, ישתנה, יימחק), בלי לגעת בכלום. apply מבצע. תמיד קוראים את ה-plan לפני apply, במיוחד שורות של destroy.
</details>

<details><summary><b>4. מה זה module, ולמה השתמשת במודולים?</b></summary>

חבילה של קוד Terraform שאפשר להשתמש בה שוב, כמו פונקציה. השתמשתי במודולים הרשמיים של הקהילה ל-VPC ול-EKS, כי ל-EKS לבד צריך עשרות משאבים (IAM, security groups, OIDC). את ה-S3 כתבתי עם resources רגילים, כדי שכל חלק יהיה גלוי. הגרסאות נעולות.
</details>

<details><summary><b>5. למה השרתים ב-private subnet?</b></summary>

אין להם IP ציבורי, אז אי אפשר לתקוף אותם ישירות מהאינטרנט. משתמשים נכנסים רק דרך Load Balancer ב-public subnet. השרתים יוצאים החוצה (להוריד Images) דרך NAT Gateway.
</details>

<details><summary><b>6. מה זה IRSA, ולמה זה עדיף על Access Keys?</b></summary>

IAM Roles for Service Accounts: פוד מקבל הרשאות AWS לפי ה-ServiceAccount שלו. אין מפתחות קבועים שאפשר לגנוב או לשכוח לסובב. ההרשאה זמנית ומוגבלת לפוד אחד ולפעולות שהוא צריך. אצלי: פוד הגיבוי יכול רק לכתוב ולקרוא בתיקייה אחת, ולא למחוק.
</details>

<details><summary><b>7. איך מגיעה סיסמת ה-DB לפוד ב-AWS?</b></summary>

Terraform יוצר סיסמה אקראית ושומר אותה ב-Secrets Manager. ‏ExternalSecrets, עם IRSA שמותר לו לקרוא רק את הסוד הזה, מעתיק אותה ל-Secret בשם `db-credentials`, אותו שם שה-Charts משתמשים בו מקומית. אז ה-Charts לא משתנים בכלל.
</details>

<details><summary><b>8. מה ההבדל בין HPA ל-Karpenter?</b></summary>

HPA מוסיף **פודים** לפי CPU. כשאין מקום לפודים החדשים, הם נשארים Pending, ואז Karpenter מוסיף **שרת EC2** בגודל המתאים. כשהעומס יורד, Karpenter מוחק שרתים ריקים. ה-PDB שהוספנו בשלב 6 שומר שהאפליקציה לא נופלת כשהוא מאחד שרתים.
</details>

<details><summary><b>9. למה ה-DB לא על שרת של Karpenter?</b></summary>

Karpenter מזיז ומוחק שרתים כדי לחסוך, וזה מעולה לפודים בלי מצב. ל-DB יש דיסק EBS שקשור לאזור זמינות אחד, ואני לא רוצה שהוא יזוז. לכן הוא על node group קבוע עם taint, וה-NodePool של Karpenter יוצר רק שרתים עם `role=app`.
</details>

<details><summary><b>10. הסריקה מצאה בעיות. איך החלטת מה לתקן?</b></summary>

תיקנתי את מה שמסוכן באמת: ה-API היה פתוח לכל העולם. את השאר בדקתי אחד-אחד, וכתבתי בקובץ `.trivyignore` למה הם מקובלים. התעלמות בלי סיבה כתובה היא הסתרת בעיה.
</details>

<details><summary><b>11. אמרת שלא הרצת apply. אז איך אתה יודע שזה עובד?</b></summary>

בכנות: validate וסריקה בודקים שהקוד תקין ובטוח, לא ש-AWS יקבל אותו. דברים כמו מכסות, שם bucket תפוס או גרסת Kubernetes רק `plan` ו-`apply` יגלו. בחרתי לא לשלם, וכל השאר (Charts, גיבויים, Chaos) בדקתי על Kubernetes אמיתי, מקומית וב-CI.
</details>

<details><summary><b>12. איך לא שוכחים שרתים דולקים ומשלמים?</b></summary>

`terraform destroy` בסוף כל הדגמה. התראת Budget בחשבון. ותגיות `Project` ו-`ManagedBy` על כל משאב (`default_tags`), כדי לראות ב-Cost Explorer בדיוק כמה הפרויקט עולה.
</details>
