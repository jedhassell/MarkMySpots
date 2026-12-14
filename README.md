# Mark My Spots

Curate and share your favorite places — no account required.

Mark My Spots is a small web app for making a custom map in seconds: a road trip, a neighborhood food guide, or a set of travel notes. Add formatted stories and photos to every pin, share the link with anyone, and hand out your map key only to the people who should be able to edit.

Anyone with the link can view a map. A Map Key is optional. Leave it blank and anyone can edit. Set one and only people with the key can add or change spots.

## What you can do

**Share with a map key.** Visitors can explore the map from the link. Set a Map Key to keep editing private, or share a one-click edit link with friends. There are no accounts.

**Write notes and add photos.** Each spot can hold formatted notes, tips, and links, plus a multi-photo gallery with a full-screen lightbox.

**Search, drop, and drag pins.** Search for places near the current view, double-click to drop a pin, and drag it to fine-tune the location. Color-code spots, pick an icon, and switch the map style: Voyager, Light, Dark, Satellite, or Street.

Maps live at a short URL based on the title, such as `/tokyo-coffee`. Older `/m/:slug` links redirect to that address.

## Run it locally

You need Ruby 3.4.13, MySQL, and libvips.

```bash
bundle install
bin/rails db:prepare
bin/rails db:seed
bin/dev
```

The app listens on [http://localhost:3000](http://localhost:3000). Seeding creates the example map at `/example`. Unlock editing with the map key `demo-secret`.

MySQL defaults are in `config/database.yml`: user `root`, password `root`, host `db`. Override them with `DB_HOST`, `DB_USERNAME`, `DB_PASSWORD`, and `DB_PORT`.

To run MySQL and the app together with Docker:

```bash
docker compose up --build
```

That serves the app on port 3000.

## Tests

```bash
bin/rails test
```

## License

Copyright (C) 2026 Joseph Hassell

Mark My Spots is free software: you can redistribute it and/or modify it under the terms of the GNU Affero General Public License as published by the Free Software Foundation, version 3.

This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the [GNU Affero General Public License](LICENSE) for details.
