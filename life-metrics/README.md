# Life Metrics

Track your life in years, days, weeks, months, and hours alongside a visual
year progress dot-matrix right from your Noctalia bar and panel.

## Plugin

| Field | Value |
| --- | --- |
| ID | `zexorion/life-metrics` |
| Entries | Bar widget: `bar`; panel: `panel` |

## Usage

1. Enable **Life Metrics** in **Settings → Plugins** and enter your birth date
   in `YYYY-MM-DD` format.
2. Add the **Life Metrics (`bar`)** widget to your bar in **Settings → Bar**.
3. **Left-click** the bar widget (or run the command below) to open the panel,
   and **right-click** the bar widget to cycle through display modes (`Year
   Progress`, `Days Lived`, `Exact Age`, and `Days Left in Year`).

```sh
noctalia msg panel-toggle zexorion/life-metrics:panel
```

The panel provides two tabs:
- **Stats**: Exact age (`Xy Yd` and decimal years), next birthday countdown,
  total days/weeks/months/hours lived, and current year progress bar.
- **Year Matrix**: Visual dot-matrix of every day in the current calendar year.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `birthDate` | `string` | `"2000-01-01"` | Date of birth in `YYYY-MM-DD` format. |
| `barDisplayMode` | `select` | `"year_percent"` | Metric shown in the bar (`year_percent`, `days_lived`, `years_days`, or `year_days_left`). |
| `showBarIcon` | `bool` | `true` | Show or hide the hourglass icon next to the bar text. |

## Notes

- All calculations run locally in Luau using the system clock (`os.time` / `os.date`)
  with zero network requests or external dependencies.
