# Address autofill

Aere offers to save an address typed into a form, and fills a form only after the person picks a saved address. Addresses are managed in Settings ▸ Passwords & Addresses, Tools ▸ Addresses…, or the Command Bar ("Addresses").

**Addresses only, never cards** (owner, 2026-12-03). Card fields are recognised only so that they are never touched.

## How it works now

Files are in `Features/Addresses/`. Addresses are per profile in SQLite (`addresses`), not in the Keychain: they are not secrets. A country is kept as its ISO code when it is recognised.

### Which fields are address fields

`AddressPageScript` runs in the isolated `"aere"` world, main frame only. In this order:

1. `autocomplete` tokens, with `section-*`, shipping and billing. Any `cc-*` token makes a field a card field.
2. Words that mean a card or a bank account (card, cvv, expiry, iban, routing…) make it a card field, whatever its token says.
3. English words in the name, id, label, placeholder and title. `type=email` and `type=tel` decide when the text says nothing.
4. Fields are grouped by form, section, and shipping or billing. A field without a mode joins the last one in its section, for example an e-mail after the shipping fields (#167).

A field found only by words counts in a group of at least three, so a lone "Name" box offers nothing. A form with a visible password field belongs to [passwords](passwords.md). At most 300 fields are looked at.

### Suggestions

- They show when an editable address field gets focus, the page has keyboard focus, and the person can really see the field: at least 4 × 4 px, not faint (opacity is multiplied up the tree), not clipped, with readable text, inside the view (#172).
- At most 6 rows, the last used first. ↓ ↑ and Return choose; clicks in the first 0.5 s are ignored, and that time starts again when the card moves or gets other rows (#132, #174).
- No address reaches the page before a choice.
- If a field could get both, the password card wins. The address banner waits for the password banner.
- `autocomplete="off"` is ignored for suggestions, as in Safari and Chrome, but respected for the save prompt.

- Settings ▸ Passwords & Addresses ▸ "Offer to save and fill addresses" (on by default) turns the suggestions and the save prompt off. The card still works.

### Filling

- A choice belongs to one document, one origin and one focus. After a reload or a navigation the script refuses (`stale-document`, `stale-field`, `origin-mismatch`, #174).
- Only the focused field's group is filled, and only fields that are editable and that a person can see or scroll to. Hidden, clipped, faint and off-page fields never are.
- Text that is already there is never replaced, except when the focused field holds the beginning of the saved value. A menu the person changed is left alone.
- Menus match code and name of countries, US states and Canadian provinces.
- `input` and `change` events are sent.

### The save banner

- On submit, the first group with a name, a street, and a city or postal code is read, from visible fields on the page only (#177). A submit that the page handles itself is watched for 10 s.
- Values are cleaned: no control characters or text-direction overrides, at most 200 characters (e-mail 254), three street lines, 40 fields.
- **No card numbers:** 13 to 19 digits that pass the Luhn check are dropped, and `AddressManager.save` refuses them whoever calls it (#175). In a phone field only 16 digits or more count, so that long international numbers stay.
- The same name and first street line mean the same address: then it is Update, and empty parts never erase saved ones. Without a change nothing is asked.
- Plain http is allowed, unlike for passwords.
- The banner ignores presses in its first 0.5 s (#176).

### The Addresses card

A list with edit and delete (at once, with Undo), and an editor. An e-mail without "@" and a card number are refused with a sentence.

### What removes addresses

Only the card, or deleting the profile. Clear Browsing Data and Forget This Site leave them, as in Safari and Chrome. Private windows never suggest, save or open the card. Tabs that an agent controls get no autofill.

### Privacy

Values never go to logs or descriptions; `SavedAddress`, `AddressSaveOffer` and `AddressSuggestions` hide them from `dump`. The Contacts card of the person is never read.

## Limits

- Words are English only. Other languages work through `autocomplete` tokens.
- Region codes are known only for the US (with DC and Puerto Rico) and Canada.
- Two people with the same name at the same address are one entry.
- Not seen: frames (also a hosted checkout), closed shadow roots, and forms sent by script without a `submit` event (filling works there, saving doesn't).
- **A field covered by another element is filled.** The check looks at CSS only, not at what lies on top.
- Visible fields that the page adds to the group between the card and the choice are filled.
- An address split over two forms is filled one form at a time.
- Phone numbers are kept as typed; `tel-country-code` and `tel-area-code` are left alone.
- A 15-digit card number in a phone field is not caught.
- Left-to-right and right-to-left marks (U+200E, U+200F) are kept in values.
- Update doesn't say which parts change.
- In Little Arc the card takes clicks only: the keys are routed by `BrowserWindowController`.
- A page can reopen the card as often as it likes. Each time the 0.5 s starts again, so it can annoy but not fill.
- No import from other browsers or Contacts.

## How it is tested

`Features/AddressAutofillE2ETests.swift` and `+Adversarial.swift`. All addresses are fake, and card numbers are the public test numbers. They try one trap per CSS trick in the focused group, forms that change between the card and the choice, choices raced against navigations, timed clicks, frames, Split View, Peek and Little Arc, 25 submits in a row, and a search for card digits in the raw database file. Order matters: a fill moves the address to the top of the next suggestions (#169). A downgraded database in a test must drop tables that were added later (#170).
