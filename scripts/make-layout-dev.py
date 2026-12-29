"""Build or verify the authored TypeTune development set. No model or user data."""

import argparse
import json
import re
from pathlib import Path


FIXTURE = Path(__file__).resolve().parents[1] / "fixtures" / "layout-dev.jsonl"
OTHER = {"ru": "en", "en": "ru"}
KEYS = {
    "en": """`qwertyuiop[]asdfghjkl;'zxcvbnm,./~QWERTYUIOP{}ASDFGHJKL:"ZXCVBNM<>?""",
    "ru": "ёйцукенгшщзхъфывапролджэячсмитьбю.ЁЙЦУКЕНГШЩЗХЪФЫВАПРОЛДЖЭЯЧСМИТЬБЮ,",
}
MAP = {lang: str.maketrans(keys, KEYS[OTHER[lang]]) for lang, keys in KEYS.items()}
FIELDS = set("id group context typed source alternate expected category expectedText expectedSource".split())


def validate(row):
    if set(row) != FIELDS or any(type(value) is not str for value in row.values()):
        raise ValueError("expected exactly ten string fields")
    if not row["id"] or row["group"] not in {"ru", "en", "mixed"} or not re.fullmatch("[a-z_]+", row["category"]):
        raise ValueError("invalid id, group or category")
    context, typed, source = row["context"], row["typed"], row["source"]
    if context and (not context.endswith(" ") or context.strip() != context[:-1] or len(context.splitlines()) != 1):
        raise ValueError("expected a single line ending in a space")
    if not typed or typed.split() != [typed] or source not in OTHER:
        raise ValueError("expected one token and its input source")
    if row["alternate"] != typed.translate(MAP[source]):
        raise ValueError("wrong alternate")
    action = row["expected"]
    if action not in {"keep", "switch", "review"}:
        raise ValueError("unknown decision")
    if row["expectedText"] != (row["alternate"] if action == "switch" else typed):
        raise ValueError("wrong expectedText")
    if row["expectedSource"] != (OTHER[source] if action == "switch" else source):
        raise ValueError("wrong expectedSource")


# For pairs, each line names a category and the intended text, ending at the
# target word. Only the last token is retyped using the other keyboard.
RU = """
opening привет
collision Это дело моих рук
collision Наша пересадка будет в Уфе
collision Можно взять еще
common Я забыл дома зарядку
common Завтра утром пройдёт дождь
common У меня сел телефон
common Закажи столик на двоих
common Давай перенесём встречу на пятницу
common Письмо попало в спам
common У лифта лежит посылка
common Давно хочу научиться плавать
common Сколько стоит доставка
common Я буду через минуту
common Подскажи дорогу до вокзала
common Мы свернули слишком рано
common Кто последний в очереди
common На кухне пахнет корицей
common Мы заняли места у окна
common Возьми с собой паспорт
common Я отправила тебе приглашение
common Поезд идёт без остановок
common Посмотрим фильм после ужина
common Пришли ссылку на запись
common Откуда открывается лучший вид
common Кошка спряталась под диваном
common Дети уже спят
common По дороге куплю молоко
common Как прошла тренировка
common Оставь ключи у соседей
common У вас найдётся карандаш
common Ничего страшного, я подожду
common Подключи наушники к ноутбуку
common Не забудь закрыть окно
common Спасибо за быстрый ответ
common Проверь сумму в договоре
common Занятие закончилось вовремя
common Скинь номер заказа
common Я поставил воду на плиту
common На этой неделе я работаю удалённо
common Для регистрации нужен адрес
common Запиши меня на среду
common Курьер позвонит заранее
common К вечеру обещали ветер
common Скоро начнётся спектакль
common Вход со стороны парка
common Кажется, я простудился
common Где ты оставил велосипед
common Ближайшая аптека за углом
common Чем могу помочь
common На полке стоят книги
common Я потерял вторую перчатку
common По воскресеньям рынок закрыт
common Они решили поехать поездом
common Утром город выглядел иначе
common Билеты поступят в продажу завтра
common Никто не помнит пароль
common Возвращайся до темноты
common Нужна твоя подпись
common Хочу попробовать другой размер
common Я не успел на автобус
common Сразу за мостом поверни направо
common Суп получился слишком острым
common Пожалуй, останусь дома
common Слышишь, как поют птицы
common Она обещала всё объяснить
common Рабочие закончили ремонт
common Сохрани изменения перед выходом
common Сколько времени займёт проверка
common Посмотри, кто пришёл
common У нас кончилась бумага
common Расписание изменилось в понедельник
common Похоже, я перепутал даты
common Открой последнюю версию документа
common Пёс лает на белку
common С утра не работает интернет
common Сегодня можно уйти пораньше
common Не звони, напиши сообщение
common Дорога заняла меньше часа
common Поставь будильник на семь
common Дождись зелёного сигнала
common Сможешь встретить меня в аэропорту
short Я тоже так думаю, а ты
short Это точно не я
short Кажется, кто-то сказал да
short Нам пора идти, но куда же
short Тебе чай с сахаром или без
short Решай сам, я за
short Ты едешь с нами или он
short Остались только мы
short Увидимся в
short Остались только ты и
name За рулём сегодня Анна
name Билеты забрал Сергей
name Отпуск проведём в Казани
name Рейс прибывает в Хельсинки
name К нам приехала Юля
name Заказ записан на Эльвиру
abbr В конце письма укажите ФИО
abbr К встрече подготовим ТЗ
abbr Сделай резервную копию БД
abbr Цена указана без НДС
physical На полке лежит ёжик
physical В углу стоит ёлка
physical У леса виден небольшой посёлок
physical Уточни точный подъезд
physical Давай закажем хлеб
physical Вечером сыграем в шахматы
physical По тропинке пробежала белка
physical Завтра точно смогу.
physical Я уже в пути!
physical Мы купили сыр,
"""

EN = """
opening hello
collision I saw her
collision The sign by the door said Eat
collision His brother is still a tot
common Leave the keys on the counter
common My phone ran out of battery
common I can meet you after lunch
common Please forward the receipt
common The train was surprisingly quiet
common Which stop comes next
common We should compare the prices
common I forgot to water the plants
common Did you find your jacket
common The line went around the block
common Let's reschedule for tomorrow
common I think we took a wrong turn
common Your coffee is getting cold
common I need a little more time
common The paint is still wet
common We can split the bill
common Could you check your calendar
common I hear someone at the door
common Put the leftovers in the fridge
common We're almost there
common The park opens at sunrise
common How was your flight
common We haven't booked a hotel
common Our dog is scared of thunder
common Send me the original photo
common I saved a seat for you
common I'll be back in an hour
common The baby finally fell asleep
common Can we try a smaller size
common She missed the last bus
common The neighbors moved out yesterday
common I need to renew my license
common Are you ready to order
common Thanks for the reminder
common They canceled the afternoon class
common Turn left at the light
common I found your missing glove
common The package arrived this morning
common I left my bag upstairs
common We're running low on soap
common The printer needs more paper
common Do you have any questions
common Our table is by the window
common Can you cover my shift
common The recipe calls for butter
common We decided to walk home
common Where did you park the car
common The movie starts at eight
common I brought an extra blanket
common Nobody knows what happened
common Let's share a ride
common The deadline is next week
common Will you be joining us
common I just finished the report
common Please attach a copy
common The new design looks great
common They offered a full refund
common He plays the piano
common We agreed to take turns
common Your suitcase is too heavy
common I haven't seen that episode
common The dog wants to go outside
common I'm happy to help
common That sounds like a good idea
common The lights went out again
common She keeps a notebook in her pocket
common I can pick up groceries
common The streets were empty
common Who's in charge of tickets
common My train leaves at noon
common I lost track of the score
common The weather is finally improving
common They have a spare bedroom
common Are the batteries included
common The store is closed on Sundays
common We need to update the schedule
common Could you speak more slowly
common The soup needs salt
short So did I
short Just say no
short Do you want to come in
short Please turn the light on
short That one belongs to me
short Pick it up
short You can count on us
short She asked if
short It looked like a
short I know who did it
name The call is for Amy
name We spent a week in Denver
name This package belongs to Sam
name My teacher is from Seattle
name Let me introduce Jordan
name The next station is Oxford
abbr You'll need a photo ID
abbr Please send the invoice as a PDF
abbr Can you confirm your ETA
abbr They sent the code by SMS
physical I thought you couldn't
physical No thanks, I don't
physical That's my brother's
physical See you soon.
physical Are you coming?
physical Bring apples,
physical Who ordered the fish?
physical I left my keys at Mom's
physical We can stay until Friday.
physical Can we talk later?
"""

EN_INSERTS = """
abbr Открой GitHub и создай PR
brand Исходники лежат на GitHub
brand Созвонимся через Zoom
brand Я написал тебе в Slack
brand Для теста открой Safari
brand Оплатить можно через PayPal
brand Экспортируй таблицу в Excel
brand Отчёт уже доступен в Notion
collision Как перевести местоимение her
foreign По-английски это называется keyboard
foreign Напиши в ответ просто thanks
foreign Я всегда путаю borrow и lend
foreign Найди в меню пункт Settings
abbr Для подключения нужен VPN
abbr Поменяй формат с PNG на JPEG
abbr Нам нужен доступ к API
abbr Скопируй полный URL
name Нашего нового коллегу зовут James
name В бронировании фамилия указана как Smith
foreign В приложении выбери тему Dark
"""

RU_INSERTS = """
foreign The Russian word for a window is окно
foreign I finally learned how to pronounce здравствуйте
foreign We named our study group Вместе
foreign Please translate the word спасибо
foreign How do you spell карандаш
foreign The label on the box says книги
foreign For yes in Russian, say да
foreign The last word in her message was целую
foreign His favorite Russian expression is конечно
collision What's the plural genitive of рука? The answer is рук
name My name in Russian is Мария
name The destination on the sign was Москва
abbr The Cyrillic initials on the form were РФ
brand Our meeting is in Zoom, скажи когда
brand В Slack уже пришло уведомление
brand Мне нужен доступ к GitHub до понедельника
abbr Выгрузку в CSV закончу вечером
abbr В этом PDF отсутствует страница
common Проверь, что Wi-Fi дома работает
physical После прогулки по Central Park пошёл дождь.
"""

# Single cases give the observed text directly. For a double error, the exact
# key conversion is still wrong. No spelling correction is allowed at this step.
KEEP_EN = """
literal Type the literal string ghbdtn
literal Their example ends with ghbtdn
code The variable is called userID
code Increment the value of retry_count
code The package is at v2.4.1
code Save the file as notes.txt
code Open the documentation at https://example.org/help
code Assign the first element to items[0]
code The file path is /tmp/report.csv
code Run the tests on macOS
code The example address is mail@example.org
"""

KEEP_RU = """
literal Скопируй без изменений руддщ
literal Сохрани в точности слово приевт
code Укажи в таблице ИНН_покупателя
code Вторая глава сохранена как глава2.текст
"""

DOUBLE_RU = """
double ghbtdn
double Передай всем ghbtdn
double Он так и не сказал cgfcb,jj
"""

DOUBLE_EN = """
double She was the first to say рудщд
double We live in a small цкщдв
"""

REVIEW_EN = """
typo I have a quick qusetion
typo I'll send it tomororw
"""

REVIEW_RU = """
typo Я отпарвлю
typo Остался один вопорс
"""

AMBIGUOUS_EN = """
ambiguous her
ambiguous Eat
ambiguous tot
"""

AMBIGUOUS_RU = """
ambiguous рук
ambiguous Уфе
ambiguous еще
"""


def examples():
    blocks = [
        ("ru", "ru", "pair", RU),
        ("en", "en", "pair", EN),
        ("mixed", "en", "pair", EN_INSERTS),
        ("mixed", "ru", "pair", RU_INSERTS),
        ("en", "en", "keep", KEEP_EN),
        ("ru", "ru", "keep", KEEP_RU),
        ("ru", "en", "review", DOUBLE_RU),
        ("en", "ru", "review", DOUBLE_EN),
        ("en", "en", "review", REVIEW_EN),
        ("ru", "ru", "review", REVIEW_RU),
        ("mixed", "en", "review", AMBIGUOUS_EN),
        ("mixed", "ru", "review", AMBIGUOUS_RU),
    ]
    for block, (group, lang, mode, lines) in enumerate(blocks, 1):
        for index, line in enumerate(lines.strip().splitlines(), 1):
            category, phrase = line.split(" ", 1)
            prefix, space, word = phrase.rpartition(" ")
            actions = ("keep", "switch") if mode == "pair" else (mode,)
            for action in actions:
                source = OTHER[lang] if action == "switch" else lang
                typed = word.translate(MAP[lang]) if action == "switch" else word
                yield dict(id=f"{block}-{index:03d}-{source}", group=group, context=prefix + space,
                           typed=typed, source=source, alternate=typed.translate(MAP[source]),
                           expected=action, category=category, expectedText=word, expectedSource=lang)


def check(rows):
    seen_ids, answers = set(), {}
    phrases = {group: set() for group in ("ru", "en", "mixed")}
    for row in rows:
        validate(row)
        key = (row["context"], row["typed"], row["source"])
        if row["id"] in seen_ids or key in answers:
            raise ValueError(f"duplicate id or input: {row['id']}")
        seen_ids.add(row["id"])
        answers[key] = (row["alternate"], row["expected"], row["expectedText"], row["expectedSource"])
        if row["expected"] == "switch":
            phrases[row["group"]].add(row["context"] + row["expectedText"])
    if min(len(phrases["ru"]), len(phrases["en"])) < 100 or not phrases["mixed"]:
        raise ValueError("need 100 original phrases per language and mixed examples")
    # Hand-worked cases anchor the keyboard mapping and labels independently.
    anchors = {
        ("I saw ", "her", "en"): ("рук", "keep", "her", "en"),
        ("Это дело моих ", "her", "en"): ("рук", "switch", "рук", "ru"),
        ("", "her", "en"): ("рук", "review", "her", "en"),
        ("", "ghbdtn", "en"): ("привет", "switch", "привет", "ru"),
        ("", "руддщ", "ru"): ("hello", "switch", "hello", "en"),
        ("", "ghbtdn", "en"): ("приевт", "review", "ghbtdn", "en"),
        ("Открой GitHub и создай ", "PR", "en"): ("ЗК", "keep", "PR", "en"),
        ("На полке лежит ", "`;br", "en"): ("ёжик", "switch", "ёжик", "ru"),
    }
    for key, expected in anchors.items():
        if answers.get(key) != expected:
            raise ValueError(f"unexpected answer for {key}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify the committed fixture without writing")
    args = parser.parse_args()
    rows = list(examples())
    check(rows)
    if args.check:
        actual = [json.loads(line) for line in FIXTURE.read_text(encoding="utf-8").splitlines()]
        check(actual)
        if actual != rows:
            raise ValueError("fixture differs from the authored examples")
    else:
        FIXTURE.parent.mkdir(parents=True, exist_ok=True)
        FIXTURE.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows), encoding="utf-8")
    print(f"{len(rows)} records: {FIXTURE.name}")


if __name__ == "__main__":
    main()
