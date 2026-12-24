// Hardware: Elecrow CrowPanel 3.5" HMI (SKU: DIS05035H) V2.2
// ESP32-WROVER-B (4MB Flash, 8MB PSRAM) + ILI9488 SPI + XPT2046 Touch + PWM BL
#pragma once

#include <LovyanGFX.hpp>

class LGFX_CrowPanel35 : public lgfx::LGFX_Device {
  lgfx::Panel_ILI9488 _panel;
  lgfx::Bus_SPI       _bus;
  lgfx::Light_PWM     _light;
  lgfx::Touch_XPT2046 _touch;

public:
  LGFX_CrowPanel35() {
    {
      auto cfg = _bus.config();
      cfg.spi_host   = HSPI_HOST;
      cfg.spi_mode   = 0;
      cfg.freq_write = 27000000;
      cfg.freq_read  = 16000000;
      cfg.spi_3wire  = false;
      cfg.use_lock   = true;
      cfg.dma_channel = SPI_DMA_CH_AUTO;
      cfg.pin_sclk   = 14;
      cfg.pin_mosi   = 13;
      cfg.pin_miso   = 33;  // V2.2 MISO
      cfg.pin_dc     = 2;
      _bus.config(cfg);
      _panel.setBus(&_bus);
    }

    {
      auto cfg = _panel.config();
      cfg.pin_cs          = 15;
      cfg.pin_rst         = -1;
      cfg.pin_busy        = -1;
      cfg.memory_width    = 320;
      cfg.memory_height   = 480;
      cfg.panel_width     = 320;
      cfg.panel_height    = 480;
      cfg.offset_x        = 0;
      cfg.offset_y        = 0;
      cfg.offset_rotation = 0;
      cfg.readable        = true;
      cfg.invert          = false;
      cfg.rgb_order       = false;
      cfg.dlen_16bit      = false;
      cfg.bus_shared      = true;
      _panel.config(cfg);
    }

    {
      auto cfg = _light.config();
      cfg.pin_bl      = 27;
      cfg.invert      = false;
      cfg.freq        = 12000;
      cfg.pwm_channel = 7;
      _light.config(cfg);
      _panel.setLight(&_light);
    }

    {
      auto cfg = _touch.config();
      cfg.x_min      = 200;
      cfg.x_max      = 3900;
      cfg.y_min      = 200;
      cfg.y_max      = 3900;
      cfg.pin_int    = 36;
      cfg.bus_shared = true;
      cfg.offset_rotation = 0;
      cfg.spi_host   = HSPI_HOST;
      cfg.freq       = 1000000;
      cfg.pin_sclk   = 14;
      cfg.pin_mosi   = 13;
      cfg.pin_miso   = 33;  // V2.2 MISO
      cfg.pin_cs     = 12;  // V2.2 Touch CS
      _touch.config(cfg);
      _panel.setTouch(&_touch);
    }

    setPanel(&_panel);
  }
};
