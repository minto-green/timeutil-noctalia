#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <linux/uinput.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/timerfd.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_quit = 0;

static void on_signal(int sig) {
  (void)sig;
  g_quit = 1;
}

static uint64_t now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000ULL);
}

static void sleep_ms(uint64_t ms) {
  if (ms == 0) return;
  struct timespec req = {
    .tv_sec = (time_t)(ms / 1000ULL),
    .tv_nsec = (long)((ms % 1000ULL) * 1000000ULL),
  };
  while (nanosleep(&req, &req) == -1 && errno == EINTR && !g_quit) {
  }
}

static int emit_ev(int fd, uint16_t type, uint16_t code, int32_t value) {
  struct input_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.type = type;
  ev.code = code;
  ev.value = value;
  ssize_t n = write(fd, &ev, sizeof(ev));
  return (n == (ssize_t)sizeof(ev)) ? 0 : -1;
}

static int emit_sync(int fd) {
  return emit_ev(fd, EV_SYN, SYN_REPORT, 0);
}

static int parse_button(const char *name) {
  if (!name) return -1;
  if (strcmp(name, "left") == 0) return BTN_LEFT;
  if (strcmp(name, "right") == 0) return BTN_RIGHT;
  if (strcmp(name, "middle") == 0) return BTN_MIDDLE;
  return -1;
}

typedef struct {
  int ufd;
  int tfd;
  int active;      /* 0 = idle, 1 = delaying, 2 = clicking */
  int btn_code;
  int btn_down;
  int double_click;
  uint64_t interval_ms;
  uint64_t max_clicks;
  uint64_t clicks_done;
  uint64_t delay_end_ms;
  uint64_t last_report_ms;
} State;

static void release_if_down(State *st) {
  if (st->ufd >= 0 && st->btn_down) {
    emit_ev(st->ufd, EV_KEY, (uint16_t)st->btn_code, 0);
    emit_sync(st->ufd);
    st->btn_down = 0;
  }
}

static void set_timer_ms(int tfd, uint64_t initial_ms, uint64_t interval_ms) {
  struct itimerspec its;
  memset(&its, 0, sizeof(its));
  its.it_value.tv_sec = (time_t)(initial_ms / 1000ULL);
  its.it_value.tv_nsec = (long)((initial_ms % 1000ULL) * 1000000ULL);
  its.it_interval.tv_sec = (time_t)(interval_ms / 1000ULL);
  its.it_interval.tv_nsec = (long)((interval_ms % 1000ULL) * 1000000ULL);
  timerfd_settime(tfd, 0, &its, NULL);
}

static void stop_timer(int tfd) {
  struct itimerspec its;
  memset(&its, 0, sizeof(its));
  timerfd_settime(tfd, 0, &its, NULL);
}

static void perform_click(State *st, int btn, int dbl) {
  if (st->ufd < 0) return;
  uint64_t hold = (st->interval_ms >= 25 || st->active == 0) ? 4 : 1;
  int count = dbl ? 2 : 1;
  for (int i = 0; i < count; i++) {
    st->btn_code = btn;
    st->btn_down = 1;
    emit_ev(st->ufd, EV_KEY, (uint16_t)btn, 1);
    emit_sync(st->ufd);
    sleep_ms(hold);
    emit_ev(st->ufd, EV_KEY, (uint16_t)btn, 0);
    emit_sync(st->ufd);
    st->btn_down = 0;
    if (dbl && i == 0) {
      uint64_t gap = (st->active == 2 && st->interval_ms < 80) ? 10 : 35;
      sleep_ms(gap);
    }
  }
}

static int open_uinput(void) {
  int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
  if (fd < 0) return -1;

  if (ioctl(fd, UI_SET_EVBIT, EV_KEY) < 0 ||
      ioctl(fd, UI_SET_KEYBIT, BTN_LEFT) < 0 ||
      ioctl(fd, UI_SET_KEYBIT, BTN_RIGHT) < 0 ||
      ioctl(fd, UI_SET_KEYBIT, BTN_MIDDLE) < 0 ||
      ioctl(fd, UI_SET_EVBIT, EV_REL) < 0 ||
      ioctl(fd, UI_SET_RELBIT, REL_X) < 0 ||
      ioctl(fd, UI_SET_RELBIT, REL_Y) < 0) {
    close(fd);
    return -1;
  }

  struct uinput_setup usetup;
  memset(&usetup, 0, sizeof(usetup));
  usetup.id.bustype = BUS_USB;
  usetup.id.vendor = 0x1209;
  usetup.id.product = 0x0001;
  snprintf(usetup.name, UINPUT_MAX_NAME_SIZE, "sphyr-autoclicker");

  if (ioctl(fd, UI_DEV_SETUP, &usetup) < 0 ||
      ioctl(fd, UI_DEV_CREATE) < 0) {
    close(fd);
    return -1;
  }

  sleep_ms(60);
  return fd;
}

static void stop_active(State *st, const char *reason) {
  if (st->active == 0) return;
  stop_timer(st->tfd);
  release_if_down(st);
  st->active = 0;
  printf("COUNT %llu\n", (unsigned long long)st->clicks_done);
  printf("DONE %s\n", reason ? reason : "stopped");
  fflush(stdout);
}

static void handle_line(State *st, char *line, int reply_fd) {
  size_t len = strlen(line);
  while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) {
    line[--len] = '\0';
  }
  if (len == 0) return;

  const char *reply = "OK\n";

  if (strcmp(line, "PING") == 0) {
    printf("PONG\n");
    fflush(stdout);
    reply = "PONG\n";
  } else if (strcmp(line, "QUIT") == 0) {
    stop_active(st, "quit");
    g_quit = 1;
    reply = "BYE\n";
  } else if (strcmp(line, "STOP") == 0) {
    stop_active(st, "stopped");
  } else if (strncmp(line, "CLICK ", 6) == 0) {
    char btn_str[16] = {0};
    int dbl = 0;
    if (sscanf(line + 6, "%15s %d", btn_str, &dbl) >= 1) {
      int btn = parse_button(btn_str);
      if (btn < 0) {
        printf("ERR invalid_button\n");
        fflush(stdout);
        reply = "ERR invalid_button\n";
      } else {
        perform_click(st, btn, dbl ? 1 : 0);
        printf("CLICKED\n");
        fflush(stdout);
      }
    }
  } else if (strncmp(line, "START ", 6) == 0) {
    unsigned long long interval_ms = 0;
    char btn_str[16] = {0};
    int dbl = 0;
    unsigned long long max_clicks = 0;
    unsigned long long delay_ms = 0;
    int parsed = sscanf(line + 6, "%llu %15s %d %llu %llu",
                        &interval_ms, btn_str, &dbl, &max_clicks, &delay_ms);
    if (parsed < 2) {
      printf("ERR bad_start_args\n");
      fflush(stdout);
      reply = "ERR bad_start_args\n";
    } else {
      int btn = parse_button(btn_str);
      if (btn < 0) {
        printf("ERR invalid_button\n");
        fflush(stdout);
        reply = "ERR invalid_button\n";
      } else {
        if (interval_ms < 10ULL) interval_ms = 10ULL;
        if (interval_ms > 86400000ULL) interval_ms = 86400000ULL;
        if (delay_ms > 3600000ULL) delay_ms = 3600000ULL;

        stop_timer(st->tfd);
        release_if_down(st);

        st->btn_code = btn;
        st->double_click = dbl ? 1 : 0;
        st->interval_ms = (uint64_t)interval_ms;
        st->max_clicks = (uint64_t)max_clicks;
        st->clicks_done = 0;
        st->last_report_ms = now_ms();

        if (delay_ms > 0) {
          st->active = 1;
          st->delay_end_ms = now_ms() + (uint64_t)delay_ms;
          uint64_t step = delay_ms < 200ULL ? delay_ms : 200ULL;
          set_timer_ms(st->tfd, step, step);
          printf("DELAY %llu\n", delay_ms);
          fflush(stdout);
        } else {
          st->active = 2;
          perform_click(st, st->btn_code, st->double_click);
          st->clicks_done = 1;
          printf("STARTED\n");
          printf("COUNT 1\n");
          if (st->max_clicks > 0 && st->clicks_done >= st->max_clicks) {
            st->active = 0;
            printf("DONE max_clicks\n");
          } else {
            set_timer_ms(st->tfd, st->interval_ms, st->interval_ms);
          }
          fflush(stdout);
        }
      }
    }
  } else {
    printf("ERR unknown_command\n");
    fflush(stdout);
    reply = "ERR unknown_command\n";
  }

  if (reply_fd >= 0) {
    ssize_t unused = write(reply_fd, reply, strlen(reply));
    (void)unused;
  }
}

static int setup_unix_server(const char *sock_path) {
  if (!sock_path || strlen(sock_path) >= sizeof(((struct sockaddr_un *)0)->sun_path)) {
    return -1;
  }
  unlink(sock_path);
  int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
  if (fd < 0) return -1;

  struct sockaddr_un addr;
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", sock_path);

  if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 ||
      chmod(sock_path, 0600) < 0 ||
      listen(fd, 8) < 0) {
    close(fd);
    unlink(sock_path);
    return -1;
  }
  return fd;
}

static int send_unix_command(const char *sock_path, const char *cmd) {
  if (!sock_path || !cmd || strlen(sock_path) >= sizeof(((struct sockaddr_un *)0)->sun_path)) {
    return 1;
  }
  int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
  if (fd < 0) return 1;

  struct sockaddr_un addr;
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  snprintf(addr.sun_path, sizeof(addr.sun_path), "%s", sock_path);

  if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
    close(fd);
    return 1;
  }

  size_t len = strlen(cmd);
  char *buf = malloc(len + 2);
  if (!buf) {
    close(fd);
    return 1;
  }
  memcpy(buf, cmd, len);
  buf[len] = '\n';
  buf[len + 1] = '\0';

  size_t sent = 0;
  while (sent < len + 1) {
    ssize_t n = write(fd, buf + sent, (len + 1) - sent);
    if (n <= 0) break;
    sent += (size_t)n;
  }
  free(buf);

  char rbuf[128];
  ssize_t rn = read(fd, rbuf, sizeof(rbuf) - 1);
  if (rn > 0) {
    rbuf[rn] = '\0';
    fputs(rbuf, stdout);
  }
  close(fd);
  return 0;
}

static void process_stream_fd(State *st, int fd, char *buf, size_t buf_cap, size_t *used, int reply_fd, int *eof_out) {
  for (;;) {
    ssize_t n = read(fd, buf + *used, buf_cap - 1 - *used);
    if (n > 0) {
      *used += (size_t)n;
      buf[*used] = '\0';
      char *start = buf;
      char *nl;
      while ((nl = strchr(start, '\n')) != NULL) {
        *nl = '\0';
        handle_line(st, start, reply_fd);
        start = nl + 1;
        if (g_quit) break;
      }
      size_t rem = strlen(start);
      if (start != buf && rem > 0) memmove(buf, start, rem);
      *used = rem;
      buf[*used] = '\0';
      if (*used >= buf_cap - 1) *used = 0;
    } else if (n == 0) {
      *eof_out = 1;
      break;
    } else {
      if (errno == EAGAIN || errno == EWOULDBLOCK) break;
      *eof_out = 1;
      break;
    }
  }
}

int main(int argc, char **argv) {
  if (argc > 1 && strcmp(argv[1], "--check") == 0) {
    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
      fprintf(stderr, "uinput unavailable: %s\n", strerror(errno));
      return 1;
    }
    close(fd);
    printf("ok\n");
    return 0;
  }

  if (argc >= 4 && strcmp(argv[1], "--send") == 0) {
    return send_unix_command(argv[2], argv[3]);
  }

  const char *sock_path = NULL;
  if (argc >= 3 && strcmp(argv[1], "--serve") == 0) {
    sock_path = argv[2];
  }

  struct sigaction sa;
  memset(&sa, 0, sizeof(sa));
  sa.sa_handler = on_signal;
  sigaction(SIGINT, &sa, NULL);
  sigaction(SIGTERM, &sa, NULL);
  signal(SIGPIPE, SIG_IGN);

  State st;
  memset(&st, 0, sizeof(st));
  st.ufd = open_uinput();
  if (st.ufd < 0) {
    fprintf(stderr, "ERR uinput_open: %s\n", strerror(errno));
    printf("ERR uinput_open: %s\n", strerror(errno));
    fflush(stdout);
    return 1;
  }

  st.tfd = timerfd_create(CLOCK_MONOTONIC, TFD_NONBLOCK | TFD_CLOEXEC);
  if (st.tfd < 0) {
    ioctl(st.ufd, UI_DEV_DESTROY);
    close(st.ufd);
    return 1;
  }

  int srv_fd = -1;
  if (sock_path) {
    srv_fd = setup_unix_server(sock_path);
    if (srv_fd < 0) {
      fprintf(stderr, "ERR socket_bind: %s\n", strerror(errno));
      printf("ERR socket_bind: %s\n", strerror(errno));
      fflush(stdout);
      close(st.tfd);
      ioctl(st.ufd, UI_DEV_DESTROY);
      close(st.ufd);
      return 1;
    }
  }

  printf("READY\n");
  fflush(stdout);

  int stdin_flags = fcntl(STDIN_FILENO, F_GETFL, 0);
  if (stdin_flags >= 0) fcntl(STDIN_FILENO, F_SETFL, stdin_flags | O_NONBLOCK);

  char buf[512];
  size_t used = 0;

  while (!g_quit) {
    struct pollfd fds[3];
    int nfds = 0;

    int stdin_idx = -1;
    if (!sock_path) {
      stdin_idx = nfds;
      fds[nfds].fd = STDIN_FILENO;
      fds[nfds].events = POLLIN;
      nfds++;
    }

    int timer_idx = nfds;
    fds[nfds].fd = st.tfd;
    fds[nfds].events = POLLIN;
    nfds++;

    int srv_idx = -1;
    if (srv_fd >= 0) {
      srv_idx = nfds;
      fds[nfds].fd = srv_fd;
      fds[nfds].events = POLLIN;
      nfds++;
    }

    int rc = poll(fds, (nfds_t)nfds, -1);
    if (rc < 0) {
      if (errno == EINTR) continue;
      break;
    }

    if (stdin_idx >= 0 && (fds[stdin_idx].revents & (POLLIN | POLLHUP | POLLERR))) {
      int eof = 0;
      process_stream_fd(&st, STDIN_FILENO, buf, sizeof(buf), &used, -1, &eof);
      if (eof) break;
    }

    if (srv_idx >= 0 && (fds[srv_idx].revents & POLLIN)) {
      for (;;) {
        int cfd = accept(srv_fd, NULL, NULL);
        if (cfd < 0) break;
        char cbuf[512];
        size_t cused = 0;
        int ceof = 0;
        struct pollfd cpfd = { .fd = cfd, .events = POLLIN };
        if (poll(&cpfd, 1, 200) > 0) {
          process_stream_fd(&st, cfd, cbuf, sizeof(cbuf), &cused, cfd, &ceof);
        }
        close(cfd);
      }
    }

    if (!g_quit && (fds[timer_idx].revents & POLLIN)) {
      uint64_t expirations = 0;
      ssize_t rn = read(st.tfd, &expirations, sizeof(expirations));
      (void)rn;

      if (st.active == 1) {
        uint64_t t = now_ms();
        if (t >= st.delay_end_ms) {
          st.active = 2;
          perform_click(&st, st.btn_code, st.double_click);
          st.clicks_done = 1;
          printf("STARTED\n");
          printf("COUNT 1\n");
          if (st.max_clicks > 0 && st.clicks_done >= st.max_clicks) {
            stop_timer(st.tfd);
            st.active = 0;
            printf("DONE max_clicks\n");
          } else {
            set_timer_ms(st.tfd, st.interval_ms, st.interval_ms);
          }
          fflush(stdout);
        } else {
          uint64_t rem = st.delay_end_ms - t;
          printf("DELAY %llu\n", (unsigned long long)rem);
          fflush(stdout);
        }
      } else if (st.active == 2) {
        perform_click(&st, st.btn_code, st.double_click);
        st.clicks_done += 1;
        uint64_t t = now_ms();
        if (st.max_clicks > 0 && st.clicks_done >= st.max_clicks) {
          stop_active(&st, "max_clicks");
        } else if (st.interval_ms >= 50 || (t - st.last_report_ms) >= 60) {
          st.last_report_ms = t;
          printf("COUNT %llu\n", (unsigned long long)st.clicks_done);
          fflush(stdout);
        }
      }
    }
  }

  stop_timer(st.tfd);
  release_if_down(&st);
  close(st.tfd);
  if (srv_fd >= 0) close(srv_fd);
  if (sock_path) unlink(sock_path);
  ioctl(st.ufd, UI_DEV_DESTROY);
  close(st.ufd);
  return 0;
}
