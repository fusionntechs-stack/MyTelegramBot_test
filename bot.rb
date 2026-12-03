# frozen_string_literal: true

# ============================================================================
#  Практична робота № 7. Telegram-бот на Ruby (gem telegram-bot-ruby)
#  Бот поєднує чотири завдання з таблиці варіантів:
#    № 1 «Ехо-бот»            — відповідає на будь-який текст
#    № 2 «Бот-список»          — /add, /list, /done, /clear
#    № 3 «Генератор цитат»     — /quote (цитати з quotes.json)
#    № 4 «Погодний бот»        — /weather <місто> (OpenWeatherMap API)
#  Додатково: /start, /help, /time, обробка помилок, збереження у файл.
# ============================================================================

require 'telegram/bot'
require 'cgi'
require 'json'
require 'net/http'
require 'uri'
require 'time'
require 'dotenv/load'

# ---------------------------------------------------------------------------
# Конфігурація
# ---------------------------------------------------------------------------
TELEGRAM_TOKEN   = ENV.fetch('TELEGRAM_BOT_TOKEN') { abort 'Помилка: не задано TELEGRAM_BOT_TOKEN (див. .env.example)' }
WEATHER_API_KEY  = ENV['OPENWEATHER_API_KEY']

QUOTES_PATH = File.join(__dir__, 'quotes.json')
DATA_DIR    = File.join(__dir__, 'data')
TODOS_PATH  = File.join(DATA_DIR, 'todos.json')

# ---------------------------------------------------------------------------
# Модуль збереження списку справ.
# Дані зберігаються у JSON-файлі, тому список не втрачається після
# перезапуску бота (на відміну від масиву в пам'яті).
# ---------------------------------------------------------------------------
module Todos
  module_function

  # Читає весь файл сховища: { "chat_id" => [ { "text" => ..., "done" => ... } ] }
  def load_all
    return {} unless File.exist?(TODOS_PATH)

    JSON.parse(File.read(TODOS_PATH, encoding: 'UTF-8'))
  rescue JSON::ParserError => e
    warn "[Todos] пошкоджений файл сховища, створюю новий: #{e.message}"
    {}
  end

  def save_all(all)
    Dir.mkdir(DATA_DIR) unless Dir.exist?(DATA_DIR)
    File.write(TODOS_PATH, JSON.pretty_generate(all), encoding: 'UTF-8')
  end

  # Повертає масив справ для конкретного чату
  def items(chat_id)
    load_all[chat_id.to_s] || []
  end

  # Додає справу; повертає номер доданої позиції
  def add(chat_id, text)
    all = load_all
    key = chat_id.to_s
    all[key] ||= []
    all[key] << { 'text' => text, 'done' => false }
    save_all(all)
    all[key].length
  end

  # Позначає справу виконаною; повертає текст або nil, якщо номера немає
  def mark_done(chat_id, number)
    all = load_all
    key = chat_id.to_s
    list = all[key] || []
    index = number - 1
    return nil if index.negative? || index >= list.length

    list[index]['done'] = true
    save_all(all)
    list[index]['text']
  end

  def clear(chat_id)
    all = load_all
    all.delete(chat_id.to_s)
    save_all(all)
  end
end

# ---------------------------------------------------------------------------
# Модуль роботи з зовнішнім API погоди (OpenWeatherMap).
# ---------------------------------------------------------------------------
module Weather
  module_function

  API_URL = 'https://api.openweathermap.org/data/2.5/weather'

  # Повертає рядок-відповідь для користувача (ніколи не кидає виняток)
  def for_city(city)
    if WEATHER_API_KEY.to_s.strip.empty?
      return '⚠️ Погодний сервіс не налаштований: додайте OPENWEATHER_API_KEY у файл .env'
    end

    uri = URI(API_URL)
    uri.query = URI.encode_www_form(q: city, appid: WEATHER_API_KEY, units: 'metric', lang: 'ua')

    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl     = true
    http.open_timeout = 5   # не «висимо» на мережі
    http.read_timeout = 5

    response = http.get(uri.request_uri)

    case response.code
    when '200'
      format_response(JSON.parse(response.body))
    when '404'
      "🤷 Місто «#{city}» не знайдено. Перевірте написання (наприклад: Kyiv, Lviv, Dnipro)."
    when '401'
      '⚠️ Недійсний ключ OpenWeatherMap. Новий ключ активується до 10–20 хвилин після реєстрації.'
    else
      "⚠️ Сервіс погоди повернув код #{response.code}. Спробуйте пізніше."
    end
  rescue SocketError, Net::OpenTimeout, Net::ReadTimeout => e
    "📡 Немає зв'язку з сервісом погоди (#{e.class}). Перевірте інтернет і спробуйте ще раз."
  rescue JSON::ParserError
    '⚠️ Сервіс погоди повернув некоректну відповідь.'
  end

  def format_response(data)
    main     = data['main'] || {}
    wind     = data['wind'] || {}
    weather  = (data['weather'] || [{}]).first || {}
    temp     = (main['temp'] || 0).to_f.round(1)
    feels    = (main['feels_like'] || 0).to_f.round(1)
    humidity = main['humidity']
    city_esc = CGI.escapeHTML(data['name'].to_s)
    desc_esc = CGI.escapeHTML(weather['description'].to_s.capitalize)
    wind_spd = CGI.escapeHTML(wind['speed'].to_s)

    <<~TEXT
      🌍 Погода у місті #{city_esc}:
      🌡️ Температура: #{temp}°C (відчувається як #{feels}°C)
      ☁️ #{desc_esc}
      💧 Вологість: #{humidity}%
      💨 Вітер: #{wind_spd} м/с
    TEXT
  end
end

# ---------------------------------------------------------------------------
# Модуль цитат
# ---------------------------------------------------------------------------
module Quotes
  module_function

  def random
    data = JSON.parse(File.read(QUOTES_PATH, encoding: 'UTF-8'))
    # підтримуємо обидві структури файлу: масив цитат або { "quotes": [...] }
    list = data.is_a?(Hash) ? (data['quotes'] || []) : data
    return '💬 Цитат поки немає — перевірте quotes.json' if list.empty?

    q = list.sample
    "💬 «#{CGI.escapeHTML(q['text'].to_s)}»\n— #{CGI.escapeHTML(q['author'].to_s)}"
  rescue StandardError => e
    warn "[Quotes] #{e.class}: #{e.message}"
    '💬 «Дорогу долає той, хто йде.» — народна мудрість'
  end
end

# ---------------------------------------------------------------------------
# Тексти відповідей
# ---------------------------------------------------------------------------
HELP_TEXT = <<~TEXT
  🤖 <b>Мої команди</b>

  <b>Список справ</b>
  /add &lt;справа&gt; — додати позицію
  /list — показати список
  /done &lt;номер&gt; — позначити виконаним
  /clear — очистити список

  <b>Корисне</b>
  /quote — випадкова цитата
  /weather &lt;місто&gt; — погода зараз
  /time — поточний час
  /help — ця довідка

  Напишіть будь-який текст — я повторю його (ехо-режим).
TEXT

START_TEXT = <<~TEXT
  Привіт, %<name>s! 👋
  Я навчальний бот із дисципліни «Основи штучного інтелекту».
  Вмію вести список справ, показувати погоду, генерувати цитати й повторювати текст.
  Натисніть /help, щоб побачити всі команди.
TEXT

def render_list(chat_id)
  list = Todos.items(chat_id)
  if list.empty?
    return '📋 Список порожній. Додайте першу справу: /add Купити каву'
  end

  done = list.count { |i| i['done'] }
  lines = list.each_with_index.map do |item, i|
    mark = item['done'] ? '✅' : '▫️'
    "#{mark} #{i + 1}. #{CGI.escapeHTML(item['text'].to_s)}"
  end
  "📋 <b>Ваш список</b> (#{done} з #{list.length} виконано)\n\n#{lines.join("\n")}"
end

# ---------------------------------------------------------------------------
# Обробка невідомих винятків Telegram (наприклад, спроба надіслати порожній
# текст або перевищення ліміту запитів)
# ---------------------------------------------------------------------------
def safe_send(bot, chat_id, text, parse_mode: 'HTML')
  bot.api.send_message(chat_id: chat_id, text: text, parse_mode: parse_mode)
rescue Telegram::Bot::Exceptions::ResponseError => e
  warn "[Telegram] #{e.message}"
  # повторна спроба без розмітки — якщо проблема саме в HTML
  begin
    bot.api.send_message(chat_id: chat_id, text: text.gsub(/<[^>]+>/, ''))
  rescue StandardError => e2
    warn "[Telegram] повторна спроба не вдалась: #{e2.message}"
  end
end

# ---------------------------------------------------------------------------
# Головний цикл
# ---------------------------------------------------------------------------
puts '[bot] запуск...'

loop do
  begin
    Telegram::Bot::Client.run(TELEGRAM_TOKEN) do |bot|
      bot.listen do |message|
        next unless message.respond_to?(:text) && message.text # ігноруємо фото/стікери

        chat_id = message.chat.id
        text    = message.text.strip
        raw_command, argument = text.split(' ', 2)
        command = raw_command.to_s.downcase.split('@').first

        begin
          case command
          when '/start'
            first_name = CGI.escapeHTML((message.from&.first_name || 'друже').to_s)
            safe_send(bot, chat_id, format(START_TEXT, name: first_name))

          when '/help'
            safe_send(bot, chat_id, HELP_TEXT)

          when '/add'
            if argument.to_s.strip.empty?
              safe_send(bot, chat_id, '❓ Формат: /add Купити каву')
            else
              item_text = argument.strip
              number = Todos.add(chat_id, item_text)
              safe_send(bot, chat_id, "➕ Додано під номером #{number}: #{CGI.escapeHTML(item_text)}")
            end

          when '/list'
            safe_send(bot, chat_id, render_list(chat_id))

          when '/done'
            number = argument.to_i
            if number <= 0
              safe_send(bot, chat_id, '❓ Формат: /done 2 (номер позиції зі списку)')
            else
              done_text = Todos.mark_done(chat_id, number)
              msg = done_text ? "✅ Виконано: #{CGI.escapeHTML(done_text)}" : "🤷 Позиції №#{number} немає. Надішліть /list"
              safe_send(bot, chat_id, msg)
            end

          when '/clear'
            Todos.clear(chat_id)
            safe_send(bot, chat_id, '🧹 Список очищено.')

          when '/quote'
            safe_send(bot, chat_id, Quotes.random)

          when '/weather'
            if argument.to_s.strip.empty?
              safe_send(bot, chat_id, '❓ Формат: /weather Київ')
            else
              safe_send(bot, chat_id, Weather.for_city(argument.strip))
            end

          when '/time'
            safe_send(bot, chat_id, "🕒 Зараз: #{Time.now.strftime('%H:%M:%S, %d.%m.%Y')}")

          else
            # ехо-режим для будь-якого іншого тексту
            safe_send(bot, chat_id, "🔁 #{CGI.escapeHTML(text)}\n\n(підказка: /help — список команд)")
          end
        rescue StandardError => e
          # помилка в одному запиті не повинна «вбивати» бота
          warn "[handler] #{e.class}: #{e.message}"
          safe_send(bot, chat_id, '⚠️ Внутрішня помилка під час обробки команди. Спробуйте ще раз.')
        end
      end
    end
  rescue Interrupt
    puts "\n[bot] зупинено користувачем"
    break
  rescue StandardError => e
    # мережевий збій — чекаємо та перепідключаємось
    warn "[bot] збій з'єднання: #{e.class}: #{e.message}. Перепідключення через 5 с..."
    sleep 5
  end
end
