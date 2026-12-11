--!nonstrict
-- lib/ui/signin.luau
-- Auth panel form: password tab and paste-cookie tab. Two buttons rather than
-- a segmented control (ui.segmented needs plugin API 60).
local theme = require("./theme.luau")

local M = {}

-- opts = { mode, username, password, cookie, error, busy, curlAvailable,
--          onMode, onUsername, onPassword, onCookie, onSubmit, onSignOut, signedInAs }
function M.render(opts)
	local children = {
		ui.label({
			text = noctalia.tr("panel.auth.title"),
			fontSize = theme.panelTitleSize,
			fontWeight = "bold",
			maxLines = 1,
		}),
	}

	if type(opts.signedInAs) == "string" and opts.signedInAs ~= "" then
		children[#children + 1] = ui.row({ gap = 8, align = "center" }, {
			ui.label({
				text = noctalia.tr("auth.signed_in_as", { username = opts.signedInAs }),
				fontSize = theme.metaSize,
				color = theme.muted,
				flexGrow = 1,
				maxLines = 1,
			}),
			ui.button({
				text = noctalia.tr("auth.sign_out"),
				variant = "destructive",
				controlSize = "sm",
				onClick = opts.onSignOut,
			}),
		})
	end

	children[#children + 1] = ui.row({ gap = 4 }, {
		ui.button({
			text = noctalia.tr("auth.mode_password"),
			variant = "ghost",
			controlSize = "sm",
			selected = opts.mode == "password",
			enabled = opts.curlAvailable ~= false,
			onClick = function()
				opts.onMode("password")
			end,
		}),
		ui.button({
			text = noctalia.tr("auth.mode_cookie"),
			variant = "ghost",
			controlSize = "sm",
			selected = opts.mode == "cookie",
			onClick = function()
				opts.onMode("cookie")
			end,
		}),
	})

	if opts.mode == "password" then
		if opts.curlAvailable == false then
			children[#children + 1] = ui.label({
				text = noctalia.tr("auth.curl_missing"),
				fontSize = theme.metaSize,
				color = theme.warning,
				maxLines = 3,
			})
		else
			children[#children + 1] = ui.input({
				key = "auth-username",
				value = opts.username,
				placeholder = noctalia.tr("auth.username"),
				controlSize = "md",
				focus = true,
				enabled = not opts.busy,
				onChange = opts.onUsername,
			})
			children[#children + 1] = ui.input({
				key = "auth-password",
				value = opts.password,
				placeholder = noctalia.tr("auth.password"),
				password = true,
				controlSize = "md",
				enabled = not opts.busy,
				submitOnEnter = true,
				onChange = opts.onPassword,
				onSubmit = function()
					opts.onSubmit()
				end,
			})
		end
	else
		children[#children + 1] = ui.input({
			key = "auth-cookie",
			value = opts.cookie,
			placeholder = noctalia.tr("auth.cookie"),
			controlSize = "md",
			focus = true,
			enabled = not opts.busy,
			submitOnEnter = true,
			onChange = opts.onCookie,
			onSubmit = function()
				opts.onSubmit()
			end,
		})
		children[#children + 1] = ui.label({
			text = noctalia.tr("auth.cookie_help"),
			fontSize = theme.metaSize,
			color = theme.muted,
			maxLines = 5,
		})
	end

	if type(opts.error) == "string" and opts.error ~= "" then
		children[#children + 1] = ui.label({
			text = opts.error,
			fontSize = theme.metaSize,
			color = theme.error,
			maxLines = 3,
		})
	end

	children[#children + 1] = ui.row({ gap = 8, align = "center" }, {
		ui.button({
			text = opts.busy and noctalia.tr("auth.signing_in") or noctalia.tr("auth.sign_in"),
			variant = "primary",
			controlSize = "md",
			enabled = not opts.busy,
			onClick = function()
				opts.onSubmit()
			end,
		}),
		ui.label({
			text = noctalia.tr("auth.privacy"),
			fontSize = 10,
			color = theme.muted,
			flexGrow = 1,
			maxLines = 3,
		}),
	})

	return ui.column({ gap = 10, padding = theme.pad, flexGrow = 1 }, children)
end

return M
