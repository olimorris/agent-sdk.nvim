---The SDK's logger, writing to agentsdk.log in stdpath("log"). Plugins can write to it and change its level
return vim.log.new({ name = "agentsdk" })
