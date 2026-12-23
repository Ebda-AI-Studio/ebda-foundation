# Ebda Store copy glossary (UIUX F4)

One term per concept, Arabic (Egyptian) and English, for sign-in, sign-up, forgot, reset and onboarding on Store and accounts. Source: design briefs B1.4 and B2.6 (2026-11-30, `business/ebda/plans`). Guard G8
(`glossaryIssues` in `packages/foundation/src/glossary.ts`) fails when a "Never" variant appears in the `messages/*.json` of a product, inside the scopes below; the Never column here is checked against the code list by a test.

Scopes (namespaces the guard reads): `login`, `signup`, `forgot`, `reset`, `onboarding.signup`, `onboarding.sent`. `apps/accounts` renders its own HTML and copies this table by hand.

| Concept | Arabic (always) | English (always) | Never |
|---|---|---|---|
| password | كلمة السر | Password | كلمة المرور، الباسورد |
| email | الإيميل | Email | البريد الإلكتروني، عنوان البريد الإلكتروني |
| mobile | رقم الموبايل | Mobile number | رقم الهاتف، الجوال |
| sign in (title + button) | تسجيل الدخول / ادخل | Sign in / Sign in | سجّل الدخول، الدخول |
| create (title / button) | افتح متجرك / افتح المتجر | Create your store / Create store | أنشئ متجرك، إنشاء حسابي |
| back link | ارجع لتسجيل الدخول | Back to sign in | العودة لتسجيل الدخول، رجوع لتسجيل الدخول |
| have an account | عندك حساب؟ ادخل | Have an account? Sign in | لديك حساب بالفعل؟ |
| new here | جديد على ابدأ ستور؟ افتح متجرك | New to Ebda Store? Create your store | |
| forgot | نسيت كلمة السر؟ | Forgot password? | |
| forgot title / button | استرجاع كلمة السر / ابعت اللينك | Reset your password / Send link | رابط الاسترجاع |
| link | لينك | link | رابط |
| in progress | بنفتح متجرك… / بندخّلك… / بنبعت اللينك… | Creating your store… / Signing in… / Sending… | جارٍ… |
| required-field errors | اكتب اسمك · اكتب الإيميل · اكتب كلمة السر | Enter your name · Enter your email · Enter your password | أدخل…، يرجى |
| passwords differ | كلمتين السر مش زي بعض. | The two passwords do not match. | كلمتا السر غير متطابقتين |
| passkey | ادخل بمفتاح المرور | Sign in with a passkey | |
| remember | افتكر الإيميل بتاعي | Remember my email | تذكّر بريدي الإلكتروني |
| placeholders | `you@example.com` · `010 1234 5678` · none on password fields | same | أدخل كلمة المرور، أنشئ كلمة مرور |

## Page titles and subtitles

| Page | Title | Subtitle |
|---|---|---|
| sign in | تسجيل الدخول | ادخل وكمّل شغلك على متجرك. |
| sign up | افتح متجرك | 14 يوم ببلاش، ومش هنخصم منك حاجة النهارده. |
| forgot | استرجاع كلمة السر | اكتب الإيميل اللي بتدخل بيه، وهنبعتلك لينك تختار بيه كلمة سر جديدة. |
| reset | كلمة سر جديدة | اختار كلمة سر جديدة لحسابك. |
| dead link (kept) | اللينك ده مش شغال | لينك الاسترجاع بيشتغل مرة واحدة وبيخلص بعد 15 دقيقة. اطلب لينك جديد. (button «اطلب لينك جديد») |

## Onboarding strings (B2.6)

The B1.4 table applies to `onboarding.signup.*` and `onboarding.sent.*`. Plus:

| Key | Arabic | English |
|---|---|---|
| `flow.store.nameRequired` | اكتب اسم متجرك | Enter your store name |
| `flow.live.publishing` | بننشر متجرك… | Publishing your store… |
| `shell.back` | ارجع لابدأ ستوديو للذكاء الاصطناعي | Back to Ebda AI Studio |
| `signup.errors.passwordWeak` | removed: replaced by the live password rules (B1.5) | removed |

Setup-guide card (B3.1), header «جهّز متجرك لأول طلب» / "Get your store ready for its first order", count «{done} من {total}» / "{done} of {total}", dismiss «اخفي» / "Hide":

| Key | Title | Line | Button |
|---|---|---|---|
| add_product | ضيف أول منتج | بصورة وسعر. | ضيف منتج |
| brand | حط اللوجو واختار ألوانك | عشان متجرك يبان بتاعك. | افتح الشكل |
| shipping | حدد أسعار التوصيل | لكل محافظة سعرها. | حدد الأسعار |
| payment | اختار طرق الدفع | الدفع عند الاستلام وإنستاباي. | اختار |
| domain (optional) | اربط دومين باسمك | اختياري. متجرك شغال على لينك ابدأ ستور. | اربط |
| test_order | جرّب طلب بنفسك | اطلب من متجرك وشوف اللي العميل بيشوفه. | افتح المتجر |
| share | ابعت لينك متجرك | على واتساب أو إنستجرام. | انسخ اللينك |

English: Add your first product / With a photo and a price. / Add product · Add your logo and pick your colours / So the store looks like yours. / Open look · Set delivery prices / Each governorate has its price. / Set prices · Choose payment methods / Cash on delivery and InstaPay. / Choose · Connect your own domain / Optional. Your store works on its Ebda link. / Connect · Place a test order / Order from your store and see what a customer sees. / Open store · Share your store link / On WhatsApp or Instagram. / Copy link.
