FROM ruby:4.0

ENV RAILS_ENV=test
WORKDIR /app

COPY Gemfile Gemfile.lock ./
RUN bundle install --jobs 4

COPY . .

CMD ["sh", "bin/test"]
