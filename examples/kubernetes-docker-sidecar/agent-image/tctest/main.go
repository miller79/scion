// tctest: a real Testcontainers run (testcontainers-go): start Redis via the Docker API,
// connect through the mapped port Testcontainers reports, SET/GET, then terminate.
package main

import (
	"context"
	"fmt"
	"os"
	"time"

	"github.com/redis/go-redis/v9"
	"github.com/testcontainers/testcontainers-go"
	tcredis "github.com/testcontainers/testcontainers-go/modules/redis"
)

func main() {
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Minute)
	defer cancel()
	t0 := time.Now()
	c, err := tcredis.Run(ctx, "redis:7-alpine")
	if err != nil {
		fmt.Println("FAIL start:", err)
		os.Exit(1)
	}
	defer func() { _ = testcontainers.TerminateContainer(c) }()
	uri, err := c.ConnectionString(ctx)
	if err != nil {
		fmt.Println("FAIL conn string:", err)
		os.Exit(1)
	}
	host, _ := c.Host(ctx)
	fmt.Println("container up in", time.Since(t0).Round(time.Millisecond), "host:", host, "uri:", uri)
	opt, _ := redis.ParseURL(uri)
	rc := redis.NewClient(opt)
	if err := rc.Set(ctx, "scion", "testcontainers-ok", 0).Err(); err != nil {
		fmt.Println("FAIL SET:", err)
		os.Exit(1)
	}
	v, err := rc.Get(ctx, "scion").Result()
	if err != nil || v != "testcontainers-ok" {
		fmt.Println("FAIL GET:", v, err)
		os.Exit(1)
	}
	fmt.Println("PASS redis SET/GET via Testcontainers mapped port:", v)
}
